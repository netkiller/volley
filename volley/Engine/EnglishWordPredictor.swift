//
//  EnglishWordPredictor.swift
//  volley
//
//  Ultra-fast, frequency-ranked English word prefix predictor with:
//  - 14-day recency-decayed dynamic frequency adjustment for all words
//  - Automatic learning of new out-of-vocabulary words typed multiple times (>= 2)
//  - Smart casing preservation (lowercase, TitleCase, camelCase, ALL-CAPS)
//  - Persistent storage in ~/Library/Application Support/Volley/user_en_lexicon.json
//

import Foundation

public nonisolated struct EnglishPrediction: Equatable, Sendable {
    /// Full display word preserving the user's typed prefix casing (e.g., "Implement", "MacBook").
    public let word: String
    /// Remaining suffix to insert after the already-typed prefix (e.g., "ement", "Book").
    public let completionSuffix: String
    /// Lowercase canonical form for frequency tracking.
    public let canonicalWord: String
}

public nonisolated struct EnglishUserWordRecord: Codable, Equatable, Sendable {
    public var preferredWord: String
    public var useCount: Int
    public var lastUsedAt: TimeInterval
    public var isCustomWord: Bool

    /// Effective score combining usage count with a 14-day recency half-life.
    public func effectiveScore(now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        let ageDays = max(0.0, (now - lastUsedAt) / 86_400.0)
        let decay = pow(0.5, ageDays / 14.0)
        return Double(useCount) * decay
    }
}

public nonisolated final class EnglishWordPredictor: @unchecked Sendable {
    /// Number of times an out-of-vocabulary word must be typed before appearing in predictions.
    public static let customWordPromotionThreshold = 2

    private struct WordEntry {
        let word: String
        let baseRank: Int // Lower is more frequent (0 = highest frequency)
    }

    private struct DomainTermEntry {
        /// Exact display form from the enabled technical/developer lexicon (e.g. "SELECT * FROM", "systemctl status", "std::vector").
        let displayTerm: String
        /// Lowercase lookup key.
        let lowerTerm: String
        /// Insertion rank inside enabled domain packs (lower = higher priority).
        let rank: Int
    }

    private let lock = NSLock()
    /// Built-in dictionary indexed by 2-character lowercase prefix -> frequency-ordered entries.
    private let baseBuckets: [String: [WordEntry]]
    private let baseWordSet: Set<String>

    /// Active English domain pack terms (SQL, Linux, Java, Python, Rust, etc.) indexed by 2-char lowercase prefix.
    private var domainBuckets: [String: [DomainTermEntry]] = [:]
    private var domainTermSet: Set<String> = []

    /// Learned custom words (canonical lowercase -> record) that have reached promotion threshold.
    private var customBuckets: [String: [String]] = [:]
    /// All tracked user words (both built-in frequency boosts and custom OOV words).
    private var userRecords: [String: EnglishUserWordRecord] = [:]

    private let storageURL: URL?
    private let saveQueue = DispatchQueue(label: "cn.netkiller.volley.en-lexicon-save", qos: .utility)

    public let totalWordCount: Int

    public static var defaultUserStorageURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Volley", isDirectory: true)
            .appendingPathComponent("user_en_lexicon.json")
    }

    public convenience init?(bundle: Bundle = .main) {
        let url = bundle.url(forResource: "volley_en_words", withExtension: "txt")
            ?? bundle.url(forResource: "volley_en_words", withExtension: "txt", subdirectory: "Resources")
        guard let url, let content = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        self.init(wordListContent: content, userStorageURL: Self.defaultUserStorageURL)
    }

    /// Words ending in `-s` that are NOT regular plurals of the truncated stem
    /// (e.g. `does` != plural of `doe`, `news` != plural of `new`, `lens` != plural of `len`).
    private static let nonPluralExceptions: Set<String> = [
        "does", "goes", "news", "thanks", "always", "sometimes", "besides",
        "towards", "forwards", "backwards", "upwards", "downwards", "afterwards",
        "lens", "vegas", "trans", "evans", "philippines", "pants", "jeans",
        "odds", "earnings", "savings", "clothes", "scissors", "glasses",
        "premises", "series", "species", "ours", "yours", "theirs", "hers",
        "its", "his", "this", "was", "has", "yes",
    ]

    public init(wordListContent: String, userStorageURL: URL? = nil) {
        var rawWords: [String] = []
        var rawRankByWord: [String: Int] = [:]
        let lines = wordListContent.split(whereSeparator: \.isNewline)
        rawWords.reserveCapacity(16_000)
        rawRankByWord.reserveCapacity(16_000)

        for raw in lines {
            let w = raw.trimmingCharacters(in: .whitespaces).lowercased()
            guard w.count >= 3 else { continue }
            guard rawRankByWord[w] == nil else { continue }
            rawRankByWord[w] = rawWords.count
            rawWords.append(w)
        }

        // Promote singular base forms directly ahead of higher-ranked plural inflections
        // (e.g. "picture" #550 ahead of "pictures" #276, "service" ahead of "services",
        // "category" ahead of "categories", "endpoint" ahead of "endpoints").
        var effectiveRank = rawWords.indices.map { Double($0) }
        for (idx, word) in rawWords.enumerated() {
            guard let singular = Self.singularBaseForm(of: word, in: rawRankByWord),
                  let singularIdx = rawRankByWord[singular],
                  singularIdx > idx else {
                continue
            }
            let promoted = Double(idx) - 0.5
            if promoted < effectiveRank[singularIdx] {
                effectiveRank[singularIdx] = promoted
            }
        }

        let orderedIndices = rawWords.indices.sorted { lhs, rhs in
            if effectiveRank[lhs] != effectiveRank[rhs] {
                return effectiveRank[lhs] < effectiveRank[rhs]
            }
            return lhs < rhs
        }

        var map: [String: [WordEntry]] = [:]
        map.reserveCapacity(600)
        for (finalRank, origIdx) in orderedIndices.enumerated() {
            let w = rawWords[origIdx]
            let key = String(w.prefix(2))
            map[key, default: []].append(WordEntry(word: w, baseRank: finalRank))
        }

        self.baseBuckets = map
        self.baseWordSet = Set(rawWords)
        self.totalWordCount = rawWords.count
        self.storageURL = userStorageURL

        loadUserRecordsFromDisk()
    }

    /// Returns the singular base form of `word` if it is a regular English plural
    /// whose singular form exists in `knownWords`.
    private static func singularBaseForm(of word: String, in knownWords: [String: Int]) -> String? {
        guard word.count >= 4, word.hasSuffix("s"), !nonPluralExceptions.contains(word) else {
            return nil
        }

        // -ies -> -y (e.g. categories -> category, repositories -> repository)
        if word.hasSuffix("ies"), word.count >= 5 {
            let candidate = String(word.dropLast(3)) + "y"
            if knownWords[candidate] != nil {
                return candidate
            }
        }

        // -ves -> -fe / -f (e.g. knives -> knife, leaves -> leaf)
        if word.hasSuffix("ves"), word.count >= 5 {
            let stem = String(word.dropLast(3))
            if knownWords[stem + "fe"] != nil {
                return stem + "fe"
            }
            if knownWords[stem + "f"] != nil {
                return stem + "f"
            }
        }

        // -shes / -ches / -xes / -zes / -sses / -oes -> drop -es (e.g. batches -> batch, boxes -> box)
        if word.hasSuffix("shes") || word.hasSuffix("ches") || word.hasSuffix("xes")
            || word.hasSuffix("zes") || word.hasSuffix("sses") || word.hasSuffix("oes") {
            let candidate = String(word.dropLast(2))
            if candidate.count >= 3, knownWords[candidate] != nil {
                return candidate
            }
        }

        // Regular -s -> drop -s (skip non-plural -ss, -us, -is, -os, -ics endings)
        if !word.hasSuffix("ss") && !word.hasSuffix("us") && !word.hasSuffix("is")
            && !word.hasSuffix("os") && !word.hasSuffix("ics") {
            let candidate = String(word.dropLast(1))
            if candidate.count >= 3, knownWords[candidate] != nil {
                return candidate
            }
        }

        return nil
    }

    // MARK: - Domain Lexicon Integration

    /// Replaces the active technical/developer domain terms (SQL, Linux, Java, Python, Rust, etc.).
    /// Thread-safe and takes effect immediately on the next keystroke.
    public func replaceDomainTerms(_ terms: [String]) {
        var nextBuckets: [String: [DomainTermEntry]] = [:]
        var nextSet = Set<String>()
        nextBuckets.reserveCapacity(min(512, max(16, terms.count / 2)))
        nextSet.reserveCapacity(terms.count)

        var rank = 0
        for raw in terms {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 48 else { continue }
            let lower = trimmed.lowercased()
            guard nextSet.insert(lower).inserted else { continue }
            let key = String(lower.prefix(2))
            nextBuckets[key, default: []].append(
                DomainTermEntry(displayTerm: trimmed, lowerTerm: lower, rank: rank)
            )
            rank += 1
        }

        lock.lock()
        domainBuckets = nextBuckets
        domainTermSet = nextSet
        lock.unlock()
    }

    /// Returns `true` if any enabled domain lexicon entry strictly extends `prefix`
    /// (used so `_`, `-`, `.`, `:` only continue the prediction buffer for real code/CLI prefixes
    /// such as `fmt.`, `std::`, `ssh-`, `System.`, `__in` and never interfere with normal prose).
    public func hasDomainPrefixMatch(for prefix: String) -> Bool {
        guard prefix.count >= 2, prefix.count <= 46 else { return false }
        let lowerPrefix = prefix.lowercased()
        let key = String(lowerPrefix.prefix(2))

        lock.lock()
        let bucket = domainBuckets[key]
        lock.unlock()

        guard let bucket, !bucket.isEmpty else { return false }
        return bucket.contains { $0.lowerTerm.count > lowerPrefix.count && $0.lowerTerm.hasPrefix(lowerPrefix) }
    }

    // MARK: - User Memory & Learning

    /// Records a committed English word (either accepted from prediction or typed completely by the user).
    /// - Known dictionary words and enabled domain terms immediately receive frequency boost.
    /// - Unknown (OOV) words are tracked and promoted into predictions once typed `customWordPromotionThreshold` times.
    public func recordWordCommit(
        _ rawWord: String,
        isAcceptedPrediction: Bool = false,
        allowNewWord: Bool = true,
        now: TimeInterval = Date().timeIntervalSince1970
    ) {
        let trimmed = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 48 else { return }
        guard trimmed.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) else { return }
        if !isAcceptedPrediction {
            guard trimmed.count <= 28, trimmed.allSatisfy({ $0.isASCII && $0.isLetter }) else { return }
        }
        guard !Self.isDegenerateLetters(trimmed) else { return }

        let lower = trimmed.lowercased()
        lock.lock()
        let isKnown = baseWordSet.contains(lower) || domainTermSet.contains(lower)
        lock.unlock()
        if !isKnown && !allowNewWord {
            return
        }

        lock.lock()
        let isAllUpper = trimmed.allSatisfy(\.isUppercase)
        let preferredForm = isAllUpper ? lower : trimmed

        if var existing = userRecords[lower] {
            existing.useCount += 1
            existing.lastUsedAt = now
            // Prefer preserving camelCase / mixed-case if user types it explicitly
            if !isAllUpper && Self.hasInternalUppercase(trimmed) {
                existing.preferredWord = trimmed
            } else if existing.preferredWord.isEmpty {
                existing.preferredWord = preferredForm
            }
            userRecords[lower] = existing
            if existing.isCustomWord && existing.useCount >= Self.customWordPromotionThreshold {
                insertIntoCustomBucketLocked(lower)
            }
        } else {
            let initialCount = isAcceptedPrediction ? max(1, Self.customWordPromotionThreshold) : 1
            let record = EnglishUserWordRecord(
                preferredWord: preferredForm,
                useCount: initialCount,
                lastUsedAt: now,
                isCustomWord: !isKnown
            )
            userRecords[lower] = record
            if !isKnown && initialCount >= Self.customWordPromotionThreshold {
                insertIntoCustomBucketLocked(lower)
            }
        }

        // Cap persisted records to keep startup & memory ultra-light
        if userRecords.count > 4000 {
            let trimmedPairs = userRecords
                .sorted { $0.value.effectiveScore(now: now) > $1.value.effectiveScore(now: now) }
                .prefix(3200)
            userRecords = Dictionary(uniqueKeysWithValues: trimmedPairs.map { ($0.key, $0.value) })
            rebuildCustomBucketsLocked()
        }

        let snapshot = userRecords
        lock.unlock()

        persistAsync(snapshot)
    }

    /// Backwards-compatible convenience helper for accepted predictions.
    public func recordAcceptedWord(_ word: String, now: TimeInterval = Date().timeIntervalSince1970) {
        recordWordCommit(word, isAcceptedPrediction: true, allowNewWord: true, now: now)
    }

    public func userMemoryStats() -> (totalTracked: Int, learnedCustomWords: Int) {
        lock.lock()
        defer { lock.unlock() }
        let total = userRecords.count
        let learnedCustom = userRecords.values.reduce(0) { acc, rec in
            acc + ((rec.isCustomWord && rec.useCount >= Self.customWordPromotionThreshold) ? 1 : 0)
        }
        return (total, learnedCustom)
    }

    public func clearUserMemory() {
        lock.lock()
        userRecords.removeAll(keepingCapacity: true)
        customBuckets.removeAll(keepingCapacity: true)
        lock.unlock()

        if let storageURL {
            saveQueue.async {
                try? FileManager.default.removeItem(at: storageURL)
            }
        }
    }

    // MARK: - Prefix Prediction

    /// Returns up to `limit` predicted completions strictly longer than `prefix`.
    /// Priority order:
    ///   1. User-boosted known words and promoted custom learned words (recency-weighted)
    ///   2. Enabled English domain pack terms (SQL, Linux, Java, Python, Rust, etc.)
    ///   3. Generic 16k frequency-ranked built-in English dictionary
    public func predictions(
        forPrefix prefix: String,
        limit: Int = 5,
        useUserMemory: Bool = true,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [EnglishPrediction] {
        guard prefix.count >= 2, prefix.count <= 46 else { return [] }
        guard Self.isValidPredictionPrefix(prefix) else { return [] }

        let lowerPrefix = prefix.lowercased()
        let bucketKey = String(lowerPrefix.prefix(2))
        let isPureLetters = prefix.allSatisfy({ $0.isASCII && $0.isLetter })

        let baseEntries = isPureLetters ? (baseBuckets[bucketKey] ?? []) : []

        var userRanked: [(canonical: String, preferred: String, score: Double, baseRank: Int)] = []
        var domainMatches: [DomainTermEntry] = []
        var regularMatches: [WordEntry] = []
        regularMatches.reserveCapacity(limit + 2)

        lock.lock()
        let recordsSnapshot = useUserMemory ? userRecords : [:]
        let customCandidates = useUserMemory ? (customBuckets[bucketKey] ?? []) : []
        let domainEntries = domainBuckets[bucketKey] ?? []
        lock.unlock()

        var seen = Set<String>()

        // 1. Gather promoted custom learned words matching prefix
        if useUserMemory {
            for canonical in customCandidates {
                guard canonical.count > lowerPrefix.count, canonical.hasPrefix(lowerPrefix) else { continue }
                guard let rec = recordsSnapshot[canonical], rec.useCount >= Self.customWordPromotionThreshold else {
                    continue
                }
                if seen.insert(canonical).inserted {
                    userRanked.append((canonical, rec.preferredWord, rec.effectiveScore(now: now), Int.max))
                }
            }
        }

        // 2. Gather matching enabled English domain pack terms (SQL / Linux / programming languages)
        for dEntry in domainEntries {
            guard dEntry.lowerTerm.count > lowerPrefix.count, dEntry.lowerTerm.hasPrefix(lowerPrefix) else {
                continue
            }
            if useUserMemory, let rec = recordsSnapshot[dEntry.lowerTerm], rec.useCount > 0 {
                if seen.insert(dEntry.lowerTerm).inserted {
                    // Preserve domain display form unless user explicitly typed a mixed-case form
                    let preferred = Self.hasInternalUppercase(rec.preferredWord) ? rec.preferredWord : dEntry.displayTerm
                    userRanked.append((dEntry.lowerTerm, preferred, rec.effectiveScore(now: now) + 0.5, dEntry.rank))
                }
            } else {
                domainMatches.append(dEntry)
            }
        }

        // 3. Gather matching built-in dictionary words (separating user-boosted vs base-frequency)
        for entry in baseEntries {
            guard entry.word.count > lowerPrefix.count, entry.word.hasPrefix(lowerPrefix) else {
                continue
            }
            if useUserMemory, let rec = recordsSnapshot[entry.word], rec.useCount > 0 {
                if seen.insert(entry.word).inserted {
                    userRanked.append((entry.word, rec.preferredWord, rec.effectiveScore(now: now), entry.baseRank))
                }
            } else if regularMatches.count < limit {
                regularMatches.append(entry)
            }
            if regularMatches.count >= limit && recordsSnapshot.isEmpty {
                break
            }
        }

        userRanked.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-6 {
                return lhs.score > rhs.score
            }
            return lhs.baseRank < rhs.baseRank
        }

        var results: [EnglishPrediction] = []
        results.reserveCapacity(limit)

        for item in userRanked {
            results.append(makePrediction(prefix: prefix, lowerPrefix: lowerPrefix, canonical: item.canonical, preferred: item.preferred))
            if results.count >= limit { return results }
        }

        for dEntry in domainMatches {
            guard seen.insert(dEntry.lowerTerm).inserted else { continue }
            results.append(makePrediction(prefix: prefix, lowerPrefix: lowerPrefix, canonical: dEntry.lowerTerm, preferred: dEntry.displayTerm))
            if results.count >= limit { return results }
        }

        for entry in regularMatches {
            guard seen.insert(entry.word).inserted else { continue }
            results.append(makePrediction(prefix: prefix, lowerPrefix: lowerPrefix, canonical: entry.word, preferred: entry.word))
            if results.count >= limit { break }
        }

        return results
    }

    // MARK: - Formatting & Persistence Helpers

    private static func isValidPredictionPrefix(_ prefix: String) -> Bool {
        var hasLetter = false
        for ch in prefix {
            if ch.isASCII && ch.isLetter {
                hasLetter = true
            } else if ch == "_" || ch == "-" || ch == "." || ch == ":" || (ch.isASCII && ch.isNumber) {
                continue
            } else {
                return false
            }
        }
        return hasLetter || prefix.hasPrefix("__")
    }

    private func makePrediction(
        prefix: String,
        lowerPrefix: String,
        canonical: String,
        preferred: String
    ) -> EnglishPrediction {
        let lettersInPrefix = prefix.filter(\.isLetter)
        let isAllUpper = !lettersInPrefix.isEmpty && lettersInPrefix.allSatisfy(\.isUppercase)
        let isAllLower = !lettersInPrefix.isEmpty && lettersInPrefix.allSatisfy(\.isLowercase)

        let preferredLetters = preferred.filter(\.isLetter)
        let preferredIsAllUpper = !preferredLetters.isEmpty && preferredLetters.allSatisfy(\.isUppercase)

        let suffix: String
        if isAllUpper {
            suffix = String(canonical.dropFirst(lowerPrefix.count)).uppercased()
        } else if preferredIsAllUpper && isAllLower {
            // For ALL-CAPS SQL phrases like "SELECT * FROM" typed in lowercase ("sel"),
            // emit lowercase ("select * from") so direct suffix insertion stays uniform and valid SQL.
            suffix = String(canonical.dropFirst(lowerPrefix.count))
        } else if preferred.count == canonical.count,
                  String(preferred.prefix(prefix.count)) == prefix {
            // Exact case-matched prefix (e.g. "Arr" -> "ArrayList", "fmt." -> "fmt.Println", "std:" -> "std::vector")
            suffix = String(preferred.dropFirst(prefix.count))
        } else if Self.hasInternalUppercase(preferred),
                  preferred.count == canonical.count {
            // Preserve internal camelCase suffix (e.g. "console." -> "console.log", "array" -> "arrayList")
            suffix = String(preferred.dropFirst(prefix.count))
        } else {
            suffix = String(canonical.dropFirst(lowerPrefix.count))
        }

        return EnglishPrediction(
            word: prefix + suffix,
            completionSuffix: suffix,
            canonicalWord: canonical
        )
    }

    private func insertIntoCustomBucketLocked(_ canonical: String) {
        let key = String(canonical.prefix(2))
        var list = customBuckets[key] ?? []
        if !list.contains(canonical) {
            list.append(canonical)
            customBuckets[key] = list
        }
    }

    private func rebuildCustomBucketsLocked() {
        customBuckets.removeAll(keepingCapacity: true)
        for (canonical, rec) in userRecords where rec.isCustomWord && rec.useCount >= Self.customWordPromotionThreshold {
            insertIntoCustomBucketLocked(canonical)
        }
    }

    private func loadUserRecordsFromDisk() {
        guard let storageURL,
              let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([String: EnglishUserWordRecord].self, from: data) else {
            return
        }
        lock.lock()
        userRecords = decoded
        rebuildCustomBucketsLocked()
        lock.unlock()
    }

    private func persistAsync(_ snapshot: [String: EnglishUserWordRecord]) {
        guard let storageURL else { return }
        saveQueue.async {
            do {
                let dir = storageURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(snapshot)
                try data.write(to: storageURL, options: .atomic)
            } catch {
                // Non-fatal persistence failure; keep in-memory memory working
            }
        }
    }

    private static func hasInternalUppercase(_ text: String) -> Bool {
        for ch in text.dropFirst() {
            if ch.isUppercase { return true }
        }
        return false
    }

    private static func isDegenerateLetters(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard let first = lower.first else { return true }
        return lower.allSatisfy { $0 == first }
    }
}
