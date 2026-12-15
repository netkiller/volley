//
//  LLMModelDownloader.swift
//  volley
//
//  On-demand GGUF model downloader with progress tracking, cancellation, and atomic file placement.
//

import Combine
import Foundation
import os

struct LLMDownloadProgress: Equatable, Sendable {
    var fractionCompleted: Double
    var bytesWritten: Int64
    var totalBytes: Int64
}

final class LLMModelDownloader: NSObject, ObservableObject {
    static let shared = LLMModelDownloader()
    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "LLMDownloader")

    @Published private(set) var activeDownloads: [String: LLMDownloadProgress] = [:]
    @Published private(set) var lastErrorByModelID: [String: String] = [:]
    @Published private(set) var storageRevision: Int = 0

    private var session: URLSession!
    private var tasksByModelID: [String: URLSessionDownloadTask] = [:]
    private var modelIDByTaskID: [Int: String] = [:]
    private var presetByModelID: [String: LLMModelPreset] = [:]
    private var fallbackURLsByModelID: [String: [URL]] = [:]

    override private init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 3600
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func isDownloading(_ modelID: String) -> Bool {
        activeDownloads[modelID] != nil
    }

    func startDownload(preset: LLMModelPreset, mirror: LLMDownloadMirror) {
        if activeDownloads[preset.id] != nil {
            return
        }

        do {
            try LLMModelCatalog.ensureModelsDirectoryExists()
        } catch {
            lastErrorByModelID[preset.id] = "无法创建模型目录：\(error.localizedDescription)"
            return
        }

        let candidates = LLMModelCatalog.downloadCandidateURLs(for: preset, primaryMirror: mirror)
        guard let firstURL = candidates.first else {
            lastErrorByModelID[preset.id] = "未找到可用下载地址"
            return
        }

        lastErrorByModelID.removeValue(forKey: preset.id)
        presetByModelID[preset.id] = preset
        fallbackURLsByModelID[preset.id] = Array(candidates.dropFirst())
        launchDownloadTask(preset: preset, url: firstURL)
    }

    private func launchDownloadTask(preset: LLMModelPreset, url: URL) {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) VolleyIME/1.0", forHTTPHeaderField: "User-Agent")

        activeDownloads[preset.id] = LLMDownloadProgress(
            fractionCompleted: 0,
            bytesWritten: 0,
            totalBytes: 0
        )

        let task = session.downloadTask(with: request)
        tasksByModelID[preset.id] = task
        modelIDByTaskID[task.taskIdentifier] = preset.id
        task.resume()
        Self.logger.info("Started downloading \(preset.name, privacy: .public) from \(url.absoluteString, privacy: .public)")
    }

    private func tryFallbackDownload(modelID: String, failureMessage: String) {
        if let preset = presetByModelID[modelID],
           var remaining = fallbackURLsByModelID[modelID],
           !remaining.isEmpty {
            let nextURL = remaining.removeFirst()
            fallbackURLsByModelID[modelID] = remaining
            Self.logger.info("Retrying \(preset.name, privacy: .public) via fallback URL \(nextURL.absoluteString, privacy: .public)")
            launchDownloadTask(preset: preset, url: nextURL)
            return
        }

        presetByModelID.removeValue(forKey: modelID)
        fallbackURLsByModelID.removeValue(forKey: modelID)
        activeDownloads.removeValue(forKey: modelID)
        lastErrorByModelID[modelID] = failureMessage
    }

    func cancelDownload(modelID: String) {
        if let task = tasksByModelID.removeValue(forKey: modelID) {
            modelIDByTaskID.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        presetByModelID.removeValue(forKey: modelID)
        fallbackURLsByModelID.removeValue(forKey: modelID)
        activeDownloads.removeValue(forKey: modelID)
    }

    func deleteModel(_ preset: LLMModelPreset) {
        cancelDownload(modelID: preset.id)
        do {
            try LLMModelCatalog.deleteDownloadedModel(preset)
            lastErrorByModelID.removeValue(forKey: preset.id)
            storageRevision += 1
        } catch {
            lastErrorByModelID[preset.id] = "删除失败：\(error.localizedDescription)"
        }
    }

    func notifyStorageChanged() {
        storageRevision += 1
    }

    // MARK: - MainActor Handlers

    private func handleProgress(taskID: Int, bytesWritten: Int64, totalBytes: Int64) {
        guard let modelID = modelIDByTaskID[taskID] else { return }
        let fraction: Double
        if totalBytes > 0 {
            fraction = min(max(Double(bytesWritten) / Double(totalBytes), 0), 1)
        } else {
            fraction = 0
        }
        activeDownloads[modelID] = LLMDownloadProgress(
            fractionCompleted: fraction,
            bytesWritten: bytesWritten,
            totalBytes: totalBytes
        )
    }

    private func handleFinished(taskID: Int, statusCode: Int, stagedTempURL: URL?, moveError: String?) {
        guard let modelID = modelIDByTaskID.removeValue(forKey: taskID) else {
            if let stagedTempURL {
                try? FileManager.default.removeItem(at: stagedTempURL)
            }
            return
        }
        tasksByModelID.removeValue(forKey: modelID)

        if let moveError {
            tryFallbackDownload(modelID: modelID, failureMessage: moveError)
            return
        }

        guard (200...299).contains(statusCode) else {
            if let stagedTempURL {
                try? FileManager.default.removeItem(at: stagedTempURL)
            }
            tryFallbackDownload(modelID: modelID, failureMessage: "下载失败（HTTP \(statusCode)），可尝试切换下载源")
            return
        }

        guard let preset = presetByModelID[modelID], let stagedTempURL else {
            tryFallbackDownload(modelID: modelID, failureMessage: "下载文件异常，请重试")
            return
        }

        guard LLMModelCatalog.isValidModelFile(at: stagedTempURL) else {
            try? FileManager.default.removeItem(at: stagedTempURL)
            tryFallbackDownload(modelID: modelID, failureMessage: "下载内容不完整，请切换下载源重试")
            return
        }

        presetByModelID.removeValue(forKey: modelID)
        fallbackURLsByModelID.removeValue(forKey: modelID)
        activeDownloads.removeValue(forKey: modelID)

        let destination = LLMModelCatalog.localURL(for: preset)
        let fm = FileManager.default
        do {
            try LLMModelCatalog.ensureModelsDirectoryExists()
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: stagedTempURL, to: destination)
            lastErrorByModelID.removeValue(forKey: modelID)
            if VolleySettings.shared.activeLLMModelURL == nil {
                VolleySettings.shared.selectedLLMModelID = preset.id
            }
            storageRevision += 1
            Self.logger.info("Finished downloading \(preset.name, privacy: .public) -> \(destination.path, privacy: .public)")
        } catch {
            try? fm.removeItem(at: stagedTempURL)
            lastErrorByModelID[modelID] = "保存模型失败：\(error.localizedDescription)"
        }
    }

    private func handleCompletedWithError(taskID: Int, error: Error) {
        guard let modelID = modelIDByTaskID.removeValue(forKey: taskID) else { return }
        tasksByModelID.removeValue(forKey: modelID)

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            presetByModelID.removeValue(forKey: modelID)
            fallbackURLsByModelID.removeValue(forKey: modelID)
            activeDownloads.removeValue(forKey: modelID)
            return
        }
        tryFallbackDownload(modelID: modelID, failureMessage: "网络错误：\(error.localizedDescription)")
    }
}

extension LLMModelDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskID = downloadTask.taskIdentifier
        Task { @MainActor [weak self] in
            self?.handleProgress(
                taskID: taskID,
                bytesWritten: totalBytesWritten,
                totalBytes: totalBytesExpectedToWrite
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Move out of URLSession's ephemeral temp location synchronously before returning!
        let taskID = downloadTask.taskIdentifier
        let statusCode = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let stagedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("volley-gguf-\(UUID().uuidString).part")
        var moveError: String? = nil
        do {
            try FileManager.default.moveItem(at: location, to: stagedURL)
        } catch {
            moveError = "暂存下载文件失败：\(error.localizedDescription)"
        }

        Task { @MainActor [weak self] in
            self?.handleFinished(
                taskID: taskID,
                statusCode: statusCode,
                stagedTempURL: moveError == nil ? stagedURL : nil,
                moveError: moveError
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let taskID = task.taskIdentifier
        Task { @MainActor [weak self] in
            self?.handleCompletedWithError(taskID: taskID, error: error)
        }
    }
}
