//
//  LLMModelCatalog.swift
//  volley
//
//  Preset catalog and local file storage helpers for tiny Chinese GGUF models.
//

import Foundation

enum LLMDownloadMirror: String, CaseIterable, Identifiable, Sendable {
    case modelScope
    case hfMirror
    case huggingFace

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .modelScope:
            return "魔搭社区 (modelscope.cn，国内高速)"
        case .hfMirror:
            return "HF 镜像 (hf-mirror.com)"
        case .huggingFace:
            return "HuggingFace 官方"
        }
    }

    var baseURLString: String {
        switch self {
        case .modelScope:
            return "https://modelscope.cn/models"
        case .hfMirror:
            return "https://hf-mirror.com"
        case .huggingFace:
            return "https://huggingface.co"
        }
    }
}

enum LLMAcceptKey: String, CaseIterable, Identifiable, Sendable {
    case tab
    case rightArrow

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tab:
            return "Tab 键"
        case .rightArrow:
            return "右方向键 (→)"
        }
    }

    var shortBadge: String {
        switch self {
        case .tab:
            return "Tab"
        case .rightArrow:
            return "→"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .tab:
            return 48
        case .rightArrow:
            return 124
        }
    }
}

struct LLMModelPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let badge: String
    let sizeLabel: String
    let summary: String
    let repoID: String
    let modelScopeRepoID: String?
    let fileName: String
    let isBaseModel: Bool
}

enum LLMModelCatalog {
    static let customModelID = "custom"
    static let defaultPresetID = "qwen25-0.5b"

    /// Minimum valid GGUF file size (1 MiB) used to reject truncated downloads or HTML error pages.
    static let minimumValidModelBytes: Int64 = 1_048_576

    static let presets: [LLMModelPreset] = [
        LLMModelPreset(
            id: "qwen25-0.5b",
            name: "Qwen2.5-0.5B",
            badge: "推荐",
            sizeLabel: "~390 MB",
            summary: "中文续写流畅度与体积均衡，综合首选",
            repoID: "Qwen/Qwen2.5-0.5B-Instruct-GGUF",
            modelScopeRepoID: "Qwen/Qwen2.5-0.5B-Instruct-GGUF",
            fileName: "qwen2.5-0.5b-instruct-q4_k_m.gguf",
            isBaseModel: false
        ),
        LLMModelPreset(
            id: "qwen25-1.5b",
            name: "Qwen2.5-1.5B",
            badge: "精准",
            sizeLabel: "~1.0 GB",
            summary: "上下文理解更准确、大幅减少跑题，Apple Silicon 流畅运行",
            repoID: "Qwen/Qwen2.5-1.5B-Instruct-GGUF",
            modelScopeRepoID: "Qwen/Qwen2.5-1.5B-Instruct-GGUF",
            fileName: "qwen2.5-1.5b-instruct-q4_k_m.gguf",
            isBaseModel: false
        ),
        LLMModelPreset(
            id: "ernie45-0.3b",
            name: "ERNIE-4.5-0.3B",
            badge: "极轻",
            sizeLabel: "~230 MB",
            summary: "百度原生预训练续写基座，内存占用最低、响应极快",
            repoID: "unsloth/ERNIE-4.5-0.3B-PT-GGUF",
            modelScopeRepoID: "unsloth/ERNIE-4.5-0.3B-PT-GGUF",
            fileName: "ERNIE-4.5-0.3B-PT-Q4_K_M.gguf",
            isBaseModel: true
        ),
        LLMModelPreset(
            id: "minicpm4-0.5b",
            name: "MiniCPM4-0.5B",
            badge: "端侧",
            sizeLabel: "~320 MB",
            summary: "面壁智能端侧优化架构，中文书面语表现扎实",
            repoID: "mradermacher/MiniCPM4-0.5B-GGUF",
            modelScopeRepoID: nil,
            fileName: "MiniCPM4-0.5B.Q4_K_M.gguf",
            isBaseModel: false
        ),
        LLMModelPreset(
            id: "hunyuan-0.5b",
            name: "Hunyuan-0.5B",
            badge: "口语",
            sizeLabel: "~360 MB",
            summary: "腾讯混元轻量中文模型，贴近日常聊天与办公表达",
            repoID: "bartowski/tencent_Hunyuan-0.5B-Instruct-GGUF",
            modelScopeRepoID: "bartowski/tencent_Hunyuan-0.5B-Instruct-GGUF",
            fileName: "tencent_Hunyuan-0.5B-Instruct-Q4_K_M.gguf",
            isBaseModel: false
        )
    ]

    static func preset(id: String) -> LLMModelPreset? {
        presets.first { $0.id == id }
    }

    static func downloadURL(for preset: LLMModelPreset, mirror: LLMDownloadMirror) -> URL {
        switch mirror {
        case .modelScope:
            if let msRepo = preset.modelScopeRepoID {
                let urlString = "\(mirror.baseURLString)/\(msRepo)/resolve/master/\(preset.fileName)"
                return URL(string: urlString)!
            }
            // Fall back to hf-mirror when the preset is not hosted on ModelScope
            let fallbackString = "\(LLMDownloadMirror.hfMirror.baseURLString)/\(preset.repoID)/resolve/main/\(preset.fileName)"
            return URL(string: fallbackString)!
        case .hfMirror, .huggingFace:
            let urlString = "\(mirror.baseURLString)/\(preset.repoID)/resolve/main/\(preset.fileName)"
            return URL(string: urlString)!
        }
    }

    /// Ordered candidate URLs to try (primary mirror first, then distinct fallbacks).
    static func downloadCandidateURLs(for preset: LLMModelPreset, primaryMirror: LLMDownloadMirror) -> [URL] {
        let mirrorOrder: [LLMDownloadMirror]
        switch primaryMirror {
        case .modelScope:
            mirrorOrder = [.modelScope, .hfMirror, .huggingFace]
        case .hfMirror:
            mirrorOrder = [.hfMirror, .modelScope, .huggingFace]
        case .huggingFace:
            mirrorOrder = [.huggingFace, .modelScope, .hfMirror]
        }

        var urls: [URL] = []
        var seen = Set<String>()
        for m in mirrorOrder {
            let u = downloadURL(for: preset, mirror: m)
            if seen.insert(u.absoluteString).inserted {
                urls.append(u)
            }
        }
        return urls
    }

    static var modelsDirectoryURL: URL {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Volley", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
    }

    static func ensureModelsDirectoryExists() throws {
        try FileManager.default.createDirectory(
            at: modelsDirectoryURL,
            withIntermediateDirectories: true
        )
    }

    static func localURL(for preset: LLMModelPreset) -> URL {
        modelsDirectoryURL.appendingPathComponent(preset.fileName)
    }

    static func fileSizeBytes(at url: URL) -> Int64? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let num = attrs[.size] as? NSNumber else {
            return nil
        }
        return num.int64Value
    }

    static func isValidModelFile(at url: URL) -> Bool {
        guard let bytes = fileSizeBytes(at: url), bytes >= minimumValidModelBytes else { return false }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let magic = handle.readData(ofLength: 4)
        return magic == Data([0x47, 0x47, 0x55, 0x46]) // "GGUF"
    }

    static func isDownloaded(_ preset: LLMModelPreset) -> Bool {
        isValidModelFile(at: localURL(for: preset))
    }

    static func deleteDownloadedModel(_ preset: LLMModelPreset) throws {
        let url = localURL(for: preset)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    static func formattedByteCount(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(bytes, 0))
    }

    static func resolvedModelURL(selectedModelID: String, customModelPath: String) -> URL? {
        if selectedModelID == customModelID {
            let trimmed = customModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let url = URL(fileURLWithPath: trimmed)
            return isValidModelFile(at: url) ? url : nil
        }
        if let preset = preset(id: selectedModelID), isDownloaded(preset) {
            return localURL(for: preset)
        }
        return nil
    }

    static func resolvedModelDisplayName(selectedModelID: String, customModelPath: String) -> String {
        if selectedModelID == customModelID {
            let trimmed = customModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "未选择自定义模型" }
            return URL(fileURLWithPath: trimmed).lastPathComponent
        }
        return preset(id: selectedModelID)?.name ?? "未选择模型"
    }
}
