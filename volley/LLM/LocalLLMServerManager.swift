//
//  LocalLLMServerManager.swift
//  volley
//
//  Manages the isolated bundled `llama-server` subprocess over localhost HTTP,
//  with Apple Silicon Metal GPU acceleration, proxy bypass, and idle auto-unload.
//

import Combine
import Darwin
import Foundation
import os

enum LLMServerState: Equatable, Sendable {
    case stopped
    case starting
    case ready
    case error(String)

    var displayText: String {
        switch self {
        case .stopped:
            return "休眠中（不占内存）"
        case .starting:
            return "正在加载模型…"
        case .ready:
            return "运行中（Metal 加速）"
        case .error(let msg):
            return "异常：\(msg)"
        }
    }
}

struct LLMTokenProb: Equatable, Sendable {
    let token: String
    /// Raw pre-sampling softmax probability in [0, 1] for this generated token.
    let probability: Double
}

struct LLMCompletionResponse: Sendable {
    let text: String
    let latencyMs: Int
    let tokenProbabilities: [LLMTokenProb]
}

final class LocalLLMServerManager: ObservableObject {
    static let shared = LocalLLMServerManager()
    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "LLMServer")

    @Published private(set) var state: LLMServerState = .stopped
    @Published private(set) var activeModelPath: String? = nil
    @Published private(set) var lastLatencyMs: Int? = nil
    @Published private(set) var activePort: Int = 0

    private var process: Process?
    private var startupTask: Task<Bool, Never>?
    private var startupModelPath: String?
    private var lastActivityTime: Date = Date()
    private var idleTimer: Timer?
    private var lastStderrSnippet: String = ""

    private static var pidFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Volley", isDirectory: true)
            .appendingPathComponent("llama-server.pid")
    }

    /// Dedicated localhost URLSession that explicitly bypasses system HTTP/SOCKS proxies.
    private let localSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 8.0
        return URLSession(configuration: config)
    }()

    private init() {
        Self.cleanupOrphanServerIfNeeded()
    }

    /// Terminates any leftover llama-server process from a previous crashed/killed Volley instance.
    private static func cleanupOrphanServerIfNeeded() {
        guard let text = try? String(contentsOf: pidFileURL, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 1 else {
            return
        }
        kill(pid, SIGTERM)
        try? FileManager.default.removeItem(at: pidFileURL)
    }

    private static func writePIDFile(_ pid: Int32) {
        let dir = pidFileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? "\(pid)\n".write(to: pidFileURL, atomically: true, encoding: .utf8)
    }

    private static func removePIDFile() {
        try? FileManager.default.removeItem(at: pidFileURL)
    }

    /// Locates the bundled `llama-server` binary inside `volley.app`.
    var bundledServerExecutableURL: URL? {
        let fm = FileManager.default
        if let resURL = Bundle.main.resourceURL {
            let nested = resURL.appendingPathComponent("llama/llama-server")
            if fm.isExecutableFile(atPath: nested.path) {
                return nested
            }
            let flat = resURL.appendingPathComponent("llama-server")
            if fm.isExecutableFile(atPath: flat.path) {
                return flat
            }
        }
        return nil
    }

    var hasBundledRuntime: Bool {
        bundledServerExecutableURL != nil
    }

    // MARK: - Lifecycle

    func warmUp(modelURL: URL) {
        Task { [weak self] in
            _ = await self?.ensureRunning(modelURL: modelURL)
        }
    }

    func ensureRunning(modelURL: URL) async -> Bool {
        lastActivityTime = Date()
        let requestedPath = modelURL.path

        if state == .ready, activeModelPath == requestedPath, let proc = process, proc.isRunning {
            scheduleIdleTimer()
            return true
        }

        if let existingTask = startupTask, startupModelPath == requestedPath {
            return await existingTask.value
        }

        stop()

        guard let serverBinary = bundledServerExecutableURL else {
            state = .error("未找到内置推理引擎 llama-server")
            return false
        }

        guard LLMModelCatalog.isValidModelFile(at: modelURL) else {
            state = .error("模型文件不存在或不完整")
            return false
        }

        guard let freePort = Self.findAvailableLocalPort() else {
            state = .error("无法分配本地端口")
            return false
        }

        state = .starting
        activeModelPath = requestedPath
        activePort = freePort
        startupModelPath = requestedPath
        lastStderrSnippet = ""

        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            return await self.launchAndWaitReady(
                binaryURL: serverBinary,
                modelURL: modelURL,
                port: freePort
            )
        }
        startupTask = task
        let ok = await task.value
        if startupModelPath == requestedPath {
            startupTask = nil
            startupModelPath = nil
        }
        return ok
    }

    func stop() {
        idleTimer?.invalidate()
        idleTimer = nil

        startupTask?.cancel()
        startupTask = nil
        startupModelPath = nil

        if let proc = process {
            process = nil
            if proc.isRunning {
                proc.terminate()
                let pid = proc.processIdentifier
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.8) {
                    if proc.isRunning {
                        kill(pid, SIGKILL)
                    }
                }
            }
        }
        Self.removePIDFile()

        activePort = 0
        activeModelPath = nil
        if case .error = state {
            // Keep explicit error visible only if caller didn't explicitly stop
            state = .stopped
        } else {
            state = .stopped
        }
    }

    // MARK: - Completion Request

    func complete(
        prompt: String,
        maxTokens: Int,
        stopSequences: [String],
        modelURL: URL,
        timeoutSeconds: Double = 3.0
    ) async -> LLMCompletionResponse? {
        guard await ensureRunning(modelURL: modelURL) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }

        let port = activePort
        guard port > 0, let url = URL(string: "http://127.0.0.1:\(port)/completion") else {
            return nil
        }

        lastActivityTime = Date()
        scheduleIdleTimer()

        let payload: [String: Any] = [
            "prompt": prompt,
            "n_predict": max(4, min(maxTokens, 48)),
            // Greedy deterministic decoding avoids random topic drift on tiny 0.3B–1.5B models.
            // `n_probs: 1` (with post_sampling_probs=false) returns true pre-sampling softmax
            // probabilities so CompletionEngine can suppress low-confidence hallucinations.
            "temperature": 0.0,
            "top_k": 1,
            "repeat_penalty": 1.08,
            "n_probs": 1,
            "post_sampling_probs": false,
            "cache_prompt": true,
            "stop": stopSequences
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let startedAt = CFAbsoluteTimeGetCurrent()
        do {
            let (data, response) = try await localSession.data(for: request)
            guard !Task.isCancelled else { return nil }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = json["content"] as? String else {
                return nil
            }
            let elapsedMs = max(1, Int(((CFAbsoluteTimeGetCurrent() - startedAt) * 1000.0).rounded()))
            let tokenProbs = Self.parseTokenProbabilities(from: json["completion_probabilities"])
            lastLatencyMs = elapsedMs
            lastActivityTime = Date()
            return LLMCompletionResponse(text: content, latencyMs: elapsedMs, tokenProbabilities: tokenProbs)
        } catch {
            if (error as NSError).code != NSURLErrorCancelled {
                Self.logger.debug("LLM completion request error: \(error.localizedDescription)")
            }
            return nil
        }
    }

    /// Parses `completion_probabilities` returned by llama-server across both legacy (`probs`)
    /// and modern (`logprob` / `top_logprobs` / `prob` / `top_probs`) JSON formats.
    static func parseTokenProbabilities(from rawValue: Any?) -> [LLMTokenProb] {
        guard let entries = rawValue as? [[String: Any]], !entries.isEmpty else {
            return []
        }

        var result: [LLMTokenProb] = []
        result.reserveCapacity(entries.count)

        for entry in entries {
            let token = (entry["token"] as? String)
                ?? (entry["content"] as? String)
                ?? ""

            let prob: Double?
            if let directProb = entry["prob"] as? Double {
                prob = directProb
            } else if let directLogProb = entry["logprob"] as? Double {
                prob = exp(directLogProb)
            } else if let topProbs = entry["top_probs"] as? [[String: Any]],
                      let first = topProbs.first,
                      let p = first["prob"] as? Double {
                prob = p
            } else if let topLogProbs = entry["top_logprobs"] as? [[String: Any]],
                      let first = topLogProbs.first,
                      let lp = first["logprob"] as? Double {
                prob = exp(lp)
            } else if let legacyProbs = entry["probs"] as? [[String: Any]],
                      let first = legacyProbs.first,
                      let p = first["prob"] as? Double {
                prob = p
            } else {
                prob = nil
            }

            if let prob, prob.isFinite {
                let clamped = min(1.0, max(0.0, prob))
                result.append(LLMTokenProb(token: token, probability: clamped))
            }
        }
        return result
    }

    // MARK: - Internal Subprocess Startup & Health Polling

    private func launchAndWaitReady(binaryURL: URL, modelURL: URL, port: Int) async -> Bool {
        let proc = Process()
        proc.executableURL = binaryURL
        proc.currentDirectoryURL = binaryURL.deletingLastPathComponent()
        proc.arguments = [
            "--model", modelURL.path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "--ctx-size", "512",
            "--n-gpu-layers", "99",
            "--threads", "4",
            "--parallel", "1",
            "--no-webui",
            "--log-disable"
        ]

        let stderrPipe = Pipe()
        proc.standardOutput = Pipe()
        proc.standardError = stderrPipe

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty, let text = String(data: chunk, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastStderrSnippet = String((self.lastStderrSnippet + text).suffix(400))
            }
        }

        proc.terminationHandler = { [weak self] terminatedProc in
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor [weak self] in
                guard let self, self.process === terminatedProc else { return }
                self.process = nil
                self.activePort = 0
                if self.state == .ready {
                    self.state = .stopped
                }
            }
        }

        do {
            try proc.run()
        } catch {
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            state = .error("启动失败：\(error.localizedDescription)")
            return false
        }

        self.process = proc
        Self.writePIDFile(proc.processIdentifier)
        Self.logger.info("Spawned llama-server pid=\(proc.processIdentifier) port=\(port) model=\(modelURL.lastPathComponent)")

        guard let healthURL = URL(string: "http://127.0.0.1:\(port)/health") else {
            stop()
            state = .error("本地地址无效")
            return false
        }

        let deadline = Date().addingTimeInterval(25.0)
        while Date() < deadline {
            if Task.isCancelled {
                return false
            }
            if !proc.isRunning {
                let code = proc.terminationStatus
                let detail = lastStderrSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
                let shortMsg = detail.isEmpty ? "引擎提前退出（exit \(code)）" : String(detail.suffix(80))
                state = .error(shortMsg)
                process = nil
                activePort = 0
                return false
            }

            if await checkHealth(url: healthURL) {
                if process === proc {
                    state = .ready
                    lastActivityTime = Date()
                    scheduleIdleTimer()
                    Self.logger.info("llama-server ready on 127.0.0.1:\(port)")
                    return true
                }
                return false
            }

            try? await Task.sleep(nanoseconds: 120_000_000)
        }

        stop()
        state = .error("模型加载超时")
        return false
    }

    private func checkHealth(url: URL) async -> Bool {
        var req = URLRequest(url: url)
        req.timeoutInterval = 0.5
        do {
            let (_, resp) = try await localSession.data(for: req)
            return (resp as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    private func scheduleIdleTimer() {
        idleTimer?.invalidate()
        let minutes = VolleySettings.shared.llmIdleUnloadMinutes
        guard minutes > 0 else {
            idleTimer = nil
            return
        }

        idleTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.state == .ready else { return }
                let configuredMinutes = VolleySettings.shared.llmIdleUnloadMinutes
                guard configuredMinutes > 0 else { return }
                let idleSeconds = Date().timeIntervalSince(self.lastActivityTime)
                if idleSeconds >= Double(configuredMinutes * 60) {
                    Self.logger.info("Unloading idle llama-server after \(configuredMinutes) min")
                    self.stop()
                }
            }
        }
    }

    private static func findAvailableLocalPort() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(0)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &len)
            }
        }
        guard nameResult == 0 else { return nil }
        return Int(UInt16(bigEndian: boundAddr.sin_port))
    }
}
