//
//  DomainLexiconManager.swift
//  volley
//
//  Domain & internet buzzword lexicon management, multi-format external lexicon
//  importer (.dict.yaml / .txt / .tsv / .csv), and ultra-fast in-memory lookup index.
//

import Combine
import Foundation
import os

/// Thread-safe O(1) in-memory index for all currently enabled domain & custom lexicons.
public nonisolated final class DomainLexiconIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var exactMap: [String: [LexiconEntry]] = [:]
    private var prefixMap: [String: [LexiconEntry]] = [:]
    private var activeCount: Int = 0

    public init() {}

    public var entryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeCount
    }

    public func replaceAll(with entries: [LexiconEntry]) {
        var dedup: [String: LexiconEntry] = [:]
        dedup.reserveCapacity(entries.count)

        for entry in entries {
            let key = "\(entry.pinyin)\u{0000}\(entry.word)"
            if let existing = dedup[key] {
                if entry.weight > existing.weight {
                    dedup[key] = entry
                }
            } else {
                dedup[key] = entry
            }
        }

        var nextExact: [String: [LexiconEntry]] = [:]
        var nextPrefix: [String: [LexiconEntry]] = [:]
        nextExact.reserveCapacity(dedup.count)
        nextPrefix.reserveCapacity(dedup.count)

        for entry in dedup.values {
            nextExact[entry.pinyin, default: []].append(entry)
            let syls = entry.pinyin.split(separator: " ").map(String.init)
            let stem = UserLexiconDatabase.makePrefixStem(forSyllables: syls)
            if !stem.isEmpty {
                nextPrefix[stem, default: []].append(entry)
            }
        }

        for key in nextExact.keys {
            nextExact[key]?.sort { $0.weight > $1.weight }
        }
        for key in nextPrefix.keys {
            nextPrefix[key]?.sort { $0.weight > $1.weight }
        }

        lock.lock()
        exactMap = nextExact
        prefixMap = nextPrefix
        activeCount = dedup.count
        lock.unlock()
    }

    public func exactMatches(forPinyin pinyin: String, limit: Int = 20) -> [LexiconEntry] {
        guard !pinyin.isEmpty else { return [] }
        lock.lock()
        let matches = exactMap[pinyin]
        lock.unlock()
        guard let matches, !matches.isEmpty else { return [] }
        return matches.count <= limit ? matches : Array(matches.prefix(limit))
    }

    public func prefixStemMatches(forStem stem: String, limit: Int = 20) -> [LexiconEntry] {
        guard !stem.isEmpty else { return [] }
        lock.lock()
        let matches = prefixMap[stem]
        lock.unlock()
        guard let matches, !matches.isEmpty else { return [] }
        return matches.count <= limit ? matches : Array(matches.prefix(limit))
    }
}

/// Multi-format parser supporting Rime `.dict.yaml`, TSV/CSV (`word\tpinyin[\tweight]` or `pinyin\tword`),
/// and pure-Hanzi wordlists (auto-converting to pinyin via `pinyinResolver`).
public nonisolated enum LexiconFileParser {
    public static func parse(
        content: String,
        isYAMLHint: Bool = false,
        pinyinResolver: ((String) -> String?)? = nil
    ) -> [LexiconEntry] {
        let lines = content.components(separatedBy: .newlines)
        var startIndex = 0

        // Skip Rime `.dict.yaml` header if present (`--- ...`)
        if isYAMLHint || lines.prefix(25).contains(where: { $0.trimmingCharacters(in: .whitespaces) == "..." }) {
            if let dotsIdx = lines.prefix(60).firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "..." }) {
                startIndex = dotsIdx + 1
            }
        }

        var entries: [LexiconEntry] = []
        var seen = Set<String>()
        var defaultWeight = 110_000

        for i in startIndex..<lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("//") {
                continue
            }

            let columns: [String]
            if trimmed.contains("\t") {
                columns = trimmed.split(separator: "\t", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            } else if trimmed.contains(",") {
                columns = trimmed.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
            } else {
                // Space-separated: could be single pure-Hanzi word OR "word pinyin"
                let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0 == " " })
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                columns = parts
            }

            guard let col0 = columns.first, !col0.isEmpty else { continue }

            var rawWord: String = ""
            var rawPinyin: String = ""
            var parsedWeight: Int? = nil

            if columns.count == 1 {
                // Pure Hanzi word per line
                guard isAllHanzi(col0) else { continue }
                rawWord = col0
                guard let resolved = pinyinResolver?(rawWord) else { continue }
                rawPinyin = resolved
            } else {
                let col1 = columns[1]
                if isAllHanzi(col0) && looksLikePinyin(col1) {
                    rawWord = col0
                    rawPinyin = col1
                    if columns.count >= 3, let w = Int(columns[2]) {
                        parsedWeight = w
                    }
                } else if looksLikePinyin(col0) && isAllHanzi(col1) {
                    rawWord = col1
                    rawPinyin = col0
                    if columns.count >= 3, let w = Int(columns[2]) {
                        parsedWeight = w
                    }
                } else if isAllHanzi(col0) && Int(col1) != nil {
                    // Format: word \t weight (no pinyin)
                    rawWord = col0
                    parsedWeight = Int(col1)
                    guard let resolved = pinyinResolver?(rawWord) else { continue }
                    rawPinyin = resolved
                } else {
                    continue
                }
            }

            guard rawWord.count >= 1, rawWord.count <= 12 else { continue }
            guard let normalizedPinyin = normalizePinyin(rawPinyin, expectedSyllables: rawWord.count) else {
                continue
            }

            let dedupKey = "\(normalizedPinyin)\u{0000}\(rawWord)"
            guard seen.insert(dedupKey).inserted else { continue }

            let weight = max(1, parsedWeight ?? defaultWeight)
            if defaultWeight > 50_000 {
                defaultWeight -= 5
            }

            entries.append(
                LexiconEntry(
                    pinyin: normalizedPinyin,
                    word: rawWord,
                    weight: weight,
                    syllableCount: rawWord.count
                )
            )
        }

        return entries
    }

    public static func isAllHanzi(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isHan = (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xF900...0xFAFF).contains(v)
            if !isHan { return false }
        }
        return true
    }

    private static func looksLikePinyin(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        var hasLetter = false
        for ch in text {
            if (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || ch == "ü" || ch == "Ü" {
                hasLetter = true
            } else if ch == " " || ch == "'" || ch == ":" || (ch >= "1" && ch <= "5") {
                continue
            } else {
                return false
            }
        }
        return hasLetter
    }

    private static func normalizePinyin(_ raw: String, expectedSyllables: Int) -> String? {
        let cleaned = raw
            .lowercased()
            .replacingOccurrences(of: "u:", with: "v")
            .replacingOccurrences(of: "ü", with: "v")
            .replacingOccurrences(of: "'", with: " ")
            .filter { ($0 >= "a" && $0 <= "z") || $0 == " " }

        let parts = cleaned.split(separator: " ").map(String.init)
        if parts.count == expectedSyllables {
            return parts.joined(separator: " ")
        }

        // Handle unspaced concatenated pinyin (e.g., "zhuanhualv") via Quanpin parser
        if parts.count == 1, expectedSyllables > 1 {
            let parsed = Quanpin.parse(parts[0])
            if parsed.trailingPartialInitial == nil,
               parsed.trailingPartialPrefix == nil,
               parsed.completeSyllables.count == expectedSyllables {
                let syls = parsed.completeSyllables.compactMap { $0.primaryPinyin }
                if syls.count == expectedSyllables {
                    return syls.joined(separator: " ")
                }
            }
        }

        return nil
    }
}

// MARK: - Domain Pack Models & Manager

struct DomainPackInfo: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let icon: String
    let summary: String
    let isBuiltIn: Bool
    let entryCount: Int
    let sampleWords: [String]
}

private struct BundledDomainFile: Decodable {
    struct Pack: Decodable {
        struct Entry: Decodable {
            let w: String
            let p: String
            let f: Int
        }
        let id: String
        let name: String
        let icon: String
        let summary: String
        let defaultEnabled: Bool
        let entries: [Entry]
    }
    let version: Int
    let packs: [Pack]
}

private struct CustomPackManifestRecord: Codable, Equatable {
    let id: String
    let name: String
    let fileName: String
    let entryCount: Int
    let sampleWords: [String]
}

enum DomainLexiconError: LocalizedError {
    case unreadableFile
    case emptyLexicon

    var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "无法读取该词库文件，请确认为 UTF-8 编码文本。"
        case .emptyLexicon:
            return "未能解析到有效中文词条，请检查文件格式（支持 .dict.yaml、词+拼音 TSV/CSV 或纯中文词表）。"
        }
    }
}

final class DomainLexiconManager: ObservableObject {
    static let shared = DomainLexiconManager()
    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "DomainLexicon")
    private static let enabledPacksKey = "volley.enabledDomainPacks"

    @Published private(set) var builtInPacks: [DomainPackInfo] = []
    @Published private(set) var customPacks: [DomainPackInfo] = []
    @Published private(set) var enabledPackIDs: Set<String> = []
    @Published private(set) var activeTermCount: Int = 0
    @Published var lastStatusMessage: String? = nil

    let index = DomainLexiconIndex()

    private var entriesByPackID: [String: [LexiconEntry]] = [:]
    private var customManifest: [CustomPackManifestRecord] = []
    private let defaults: UserDefaults

    static var lexiconsDirectoryURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Volley", isDirectory: true)
            .appendingPathComponent("lexicons", isDirectory: true)
    }

    private static var manifestURL: URL {
        lexiconsDirectoryURL.appendingPathComponent("manifest.json")
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadAll()
    }

    func loadAll(bundle: Bundle = .main) {
        entriesByPackID.removeAll()
        var defaultEnabled: Set<String> = []

        // 1. Load bundled 10-domain lexicon JSON
        if let url = bundle.url(forResource: "volley_domains", withExtension: "json")
            ?? bundle.url(forResource: "volley_domains", withExtension: "json", subdirectory: "Resources"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(BundledDomainFile.self, from: data) {
            var infos: [DomainPackInfo] = []
            for pack in decoded.packs {
                let lexEntries = pack.entries.map { item in
                    LexiconEntry(
                        pinyin: item.p,
                        word: item.w,
                        weight: item.f,
                        syllableCount: item.w.count
                    )
                }
                entriesByPackID[pack.id] = lexEntries
                if pack.defaultEnabled {
                    defaultEnabled.insert(pack.id)
                }
                infos.append(
                    DomainPackInfo(
                        id: pack.id,
                        name: pack.name,
                        icon: pack.icon,
                        summary: pack.summary,
                        isBuiltIn: true,
                        entryCount: lexEntries.count,
                        sampleWords: Array(lexEntries.prefix(5).map(\.word))
                    )
                )
            }
            builtInPacks = infos
        }

        // 2. Load custom user-imported lexicons from Application Support
        loadCustomPacks()

        // 3. Restore enabled pack IDs (or apply defaults on first launch)
        if let saved = defaults.array(forKey: Self.enabledPacksKey) as? [String] {
            enabledPackIDs = Set(saved)
        } else {
            enabledPackIDs = defaultEnabled
            defaults.set(Array(enabledPackIDs), forKey: Self.enabledPacksKey)
        }

        rebuildIndex()
    }

    func isEnabled(_ packID: String) -> Bool {
        enabledPackIDs.contains(packID)
    }

    func setEnabled(_ packID: String, enabled: Bool) {
        if enabled {
            enabledPackIDs.insert(packID)
        } else {
            enabledPackIDs.remove(packID)
        }
        defaults.set(Array(enabledPackIDs), forKey: Self.enabledPacksKey)
        rebuildIndex()
    }

    func enableAllBuiltIn() {
        for pack in builtInPacks {
            enabledPackIDs.insert(pack.id)
        }
        defaults.set(Array(enabledPackIDs), forKey: Self.enabledPacksKey)
        rebuildIndex()
    }

    func disableAllBuiltIn() {
        for pack in builtInPacks {
            enabledPackIDs.remove(pack.id)
        }
        defaults.set(Array(enabledPackIDs), forKey: Self.enabledPacksKey)
        rebuildIndex()
    }

    @discardableResult
    func importLexiconFile(
        from sourceURL: URL,
        customName: String? = nil,
        lexiconDB: LexiconDatabase?
    ) throws -> DomainPackInfo {
        let content: String
        if let utf8 = try? String(contentsOf: sourceURL, encoding: .utf8) {
            content = utf8
        } else if let gb18030 = try? String(
            contentsOf: sourceURL,
            encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        ) {
            content = gb18030
        } else {
            throw DomainLexiconError.unreadableFile
        }

        let isYAML = sourceURL.lastPathComponent.lowercased().hasSuffix(".yaml")
            || sourceURL.lastPathComponent.lowercased().hasSuffix(".yml")
        let entries = LexiconFileParser.parse(
            content: content,
            isYAMLHint: isYAML,
            pinyinResolver: { word in
                lexiconDB?.resolvePinyin(forHanziWord: word)
            }
        )

        guard !entries.isEmpty else {
            throw DomainLexiconError.emptyLexicon
        }

        try FileManager.default.createDirectory(
            at: Self.lexiconsDirectoryURL,
            withIntermediateDirectories: true
        )

        let id = "custom-\(UUID().uuidString.prefix(8).lowercased())"
        let baseName = customName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String
        if let baseName, !baseName.isEmpty {
            displayName = baseName
        } else {
            var stem = sourceURL.deletingPathExtension().lastPathComponent
            if stem.hasSuffix(".dict") {
                stem = String(stem.dropLast(5))
            }
            displayName = stem.isEmpty ? "自定义词库" : stem
        }

        let fileName = "\(id).tsv"
        let destURL = Self.lexiconsDirectoryURL.appendingPathComponent(fileName)
        let tsvText = entries.map { "\($0.word)\t\($0.pinyin)\t\($0.weight)" }.joined(separator: "\n")
        try tsvText.write(to: destURL, atomically: true, encoding: .utf8)

        let samples = Array(entries.prefix(5).map(\.word))
        let record = CustomPackManifestRecord(
            id: id,
            name: displayName,
            fileName: fileName,
            entryCount: entries.count,
            sampleWords: samples
        )
        customManifest.append(record)
        saveCustomManifest()

        entriesByPackID[id] = entries
        let info = DomainPackInfo(
            id: id,
            name: displayName,
            icon: "doc.text",
            summary: "本地导入词库（\(sourceURL.lastPathComponent)）",
            isBuiltIn: false,
            entryCount: entries.count,
            sampleWords: samples
        )
        customPacks.append(info)
        enabledPackIDs.insert(id)
        defaults.set(Array(enabledPackIDs), forKey: Self.enabledPacksKey)
        rebuildIndex()

        lastStatusMessage = "已加载「\(displayName)」，共 \(entries.count) 条词条"
        Self.logger.info("Imported custom lexicon \(displayName) with \(entries.count) entries")
        return info
    }

    func deleteCustomPack(id: String) {
        guard let idx = customManifest.firstIndex(where: { $0.id == id }) else { return }
        let record = customManifest.remove(at: idx)
        let fileURL = Self.lexiconsDirectoryURL.appendingPathComponent(record.fileName)
        try? FileManager.default.removeItem(at: fileURL)
        saveCustomManifest()

        entriesByPackID.removeValue(forKey: id)
        customPacks.removeAll { $0.id == id }
        enabledPackIDs.remove(id)
        defaults.set(Array(enabledPackIDs), forKey: Self.enabledPacksKey)
        rebuildIndex()
        lastStatusMessage = "已移除自定义词库「\(record.name)」"
    }

    func searchTerms(query: String, limit: Int = 25) -> [(packName: String, entry: LexiconEntry)] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }

        var matches: [(packName: String, entry: LexiconEntry)] = []
        let allPacks = builtInPacks + customPacks
        for pack in allPacks {
            guard let list = entriesByPackID[pack.id] else { continue }
            for entry in list {
                if entry.word.contains(q)
                    || entry.pinyin.contains(q)
                    || entry.pinyin.replacingOccurrences(of: " ", with: "").contains(q) {
                    matches.append((packName: pack.name, entry: entry))
                    if matches.count >= limit {
                        return matches
                    }
                }
            }
        }
        return matches
    }

    // MARK: - Persistence & Index Rebuild

    private func loadCustomPacks() {
        customManifest.removeAll()
        customPacks.removeAll()

        guard let data = try? Data(contentsOf: Self.manifestURL),
              let records = try? JSONDecoder().decode([CustomPackManifestRecord].self, from: data) else {
            return
        }

        var validRecords: [CustomPackManifestRecord] = []
        var infos: [DomainPackInfo] = []

        for record in records {
            let fileURL = Self.lexiconsDirectoryURL.appendingPathComponent(record.fileName)
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let entries = LexiconFileParser.parse(content: content)
            guard !entries.isEmpty else { continue }

            validRecords.append(record)
            entriesByPackID[record.id] = entries
            infos.append(
                DomainPackInfo(
                    id: record.id,
                    name: record.name,
                    icon: "doc.text",
                    summary: "已导入自定义词库",
                    isBuiltIn: false,
                    entryCount: entries.count,
                    sampleWords: Array(entries.prefix(5).map(\.word))
                )
            )
        }

        customManifest = validRecords
        customPacks = infos
    }

    private func saveCustomManifest() {
        try? FileManager.default.createDirectory(
            at: Self.lexiconsDirectoryURL,
            withIntermediateDirectories: true
        )
        if let data = try? JSONEncoder().encode(customManifest) {
            try? data.write(to: Self.manifestURL, options: .atomic)
        }
    }

    private func rebuildIndex() {
        var combined: [LexiconEntry] = []
        for id in enabledPackIDs {
            if let list = entriesByPackID[id] {
                combined.append(contentsOf: list)
            }
        }
        index.replaceAll(with: combined)
        activeTermCount = index.entryCount
        Self.logger.info("Rebuilt domain lexicon index: \(self.activeTermCount) active terms across \(self.enabledPackIDs.count) packs")
    }
}
