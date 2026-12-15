//
//  CompletionEngine.swift
//  volley
//
//  Prompt construction, output sanitization, natural punctuation truncation,
//  and fallback recent-commit context ring buffer for local AI continuation.
//

import Foundation

/// Lightweight ring buffer storing recently committed text for apps whose IMK client
/// does not support `attributedSubstring(from:)`. Cleared on app switch / deactivate.
final class CompletionContextBuffer {
    private var buffer: String = ""
    private let capacity: Int

    init(capacity: Int = 120) {
        self.capacity = max(32, capacity)
    }

    var text: String { buffer }

    func append(_ committed: String) {
        guard !committed.isEmpty else { return }
        // Newline resets current paragraph context
        if committed.contains("\n") || committed.contains("\r") {
            let tail = committed.components(separatedBy: CharacterSet.newlines).last ?? ""
            buffer = String(tail.suffix(capacity))
            return
        }
        buffer.append(committed)
        if buffer.count > capacity {
            buffer = String(buffer.suffix(capacity))
        }
    }

    func deleteLastCharacter() {
        if !buffer.isEmpty {
            buffer.removeLast()
        }
    }

    func clear() {
        buffer.removeAll(keepingCapacity: true)
    }
}

enum CompletionEngine {
    static let defaultStopSequences: [String] = [
        "\n",
        "\r",
        "<|im_end|>",
        "<|endoftext|>",
        "<|end|>",
        "<|eot_id|>",
        "</s>",
        "<|user|>",
        "<|assistant|>"
    ]

    private static let sentenceEndPunctuation: Set<Character> = ["。", "！", "？", "!", "?"]
    private static let clausePunctuation: Set<Character> = ["，", "；", "：", ",", ";", "、"]
    private static let danglingOpeners: Set<Character> = ["（", "(", "《", "「", "『", "“", "‘", "[", "【", "—", "·"]
    private static let metaPrefixes: [String] = [
        "续写：", "续写:", "补全：", "补全:", "回答：", "回答:",
        "输出：", "输出:", "Assistant:", "AI:", "```"
    ]

    /// Extracts a clean, recent Chinese context window suitable for continuation.
    /// Returns `nil` when context is too short (< 2 Han characters) or looks like code/URLs.
    static func extractUsableContext(from rawText: String, maxChars: Int = 80) -> String? {
        guard !rawText.isEmpty else { return nil }

        // Only look at the current paragraph after the last newline
        let currentLine: String
        if let lastNewline = rawText.lastIndex(where: { $0 == "\n" || $0 == "\r" }) {
            currentLine = String(rawText[rawText.index(after: lastNewline)...])
        } else {
            currentLine = rawText
        }

        let trimmedStart = currentLine.drop(while: { $0 == " " || $0 == "\t" })
        let window = String(trimmedStart.suffix(maxChars))
        guard !window.isEmpty else { return nil }

        // Avoid triggering inside URLs or email addresses
        let lower = window.lowercased()
        if lower.hasSuffix("http://") || lower.hasSuffix("https://") || lower.hasSuffix("www.") {
            return nil
        }

        // Require at least 2 CJK Unified Ideographs so we don't fire on stray symbols or numbers
        let hanCount = window.unicodeScalars.reduce(0) { count, scalar in
            count + (isHanScalar(scalar) ? 1 : 0)
        }
        guard hanCount >= 2 else { return nil }

        return window
    }

    /// Builds the raw completion prompt sent to `llama-server /completion`.
    static func buildPrompt(context: String, isBaseModel: Bool) -> String {
        // `/completion` operates directly on raw text without injecting chat templates,
        // yielding the lowest latency and cleanest inline continuation for both PT and Instruct checkpoints.
        _ = isBaseModel
        return context
    }

    /// Estimates how many tokens to request so we cover `maxChars` Chinese characters without waste.
    static func recommendedMaxTokens(forMaxChars maxChars: Int) -> Int {
        // Chinese characters typically take ~1.0–1.6 BPE tokens; request a slight cushion for clean punctuation cut.
        return max(10, min(40, Int(Double(maxChars) * 1.7) + 4))
    }

    /// Sanitizes and cleanly truncates raw LLM continuation output.
    /// Returns `nil` if the output is empty, repetitive, or unsuitable for inline display.
    static func sanitize(rawOutput: String, context: String, maxChars: Int) -> String? {
        guard !rawOutput.isEmpty else { return nil }

        var text = stripThinkingBlocks(rawOutput)

        // Remove any leaked special tokens
        for token in defaultStopSequences where token.count > 1 {
            if let range = text.range(of: token) {
                text = String(text[..<range.lowerBound])
            }
        }

        // Stop at the first newline
        if let newlineIdx = text.firstIndex(where: { $0 == "\n" || $0 == "\r" }) {
            text = String(text[..<newlineIdx])
        }

        // Trim leading newlines/tabs/spaces (for Chinese inline continuation, leading spaces are usually noise)
        text = String(text.drop(while: { $0 == " " || $0 == "\t" }))
        guard !text.isEmpty else { return nil }

        // Reject explicit chat/meta prefixes
        for prefix in metaPrefixes {
            if text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        guard !text.isEmpty else { return nil }

        // Remove accidental echo of the tail of context (e.g., context ends with "会议", output starts with "会议将于")
        text = stripContextTailEcho(output: text, context: context)
        guard !text.isEmpty else { return nil }

        // Prefer stopping right after the first sentence-ending punctuation if we already have >= 3 chars
        let chars = Array(text)
        let cap = max(4, maxChars)
        var cutLength = min(chars.count, cap)

        for idx in 0..<cutLength {
            if sentenceEndPunctuation.contains(chars[idx]), idx >= 3 {
                cutLength = idx + 1
                break
            }
        }

        // If we had to truncate due to maxChars, prefer ending at a natural clause boundary
        if chars.count > cap && cutLength == cap {
            if let clauseIdx = (3..<cap).reversed().first(where: {
                sentenceEndPunctuation.contains(chars[$0]) || clausePunctuation.contains(chars[$0])
            }) {
                cutLength = clauseIdx + 1
            }
        }

        var result = String(chars[0..<cutLength]).trimmingCharacters(in: .whitespaces)

        // Avoid ending on an unclosed opening quote/bracket
        while let last = result.last, danglingOpeners.contains(last) {
            result.removeLast()
        }

        // Must have at least 1 meaningful character (Han or alphanumeric)
        let meaningfulCount = result.unicodeScalars.reduce(0) { count, scalar in
            count + ((isHanScalar(scalar) || CharacterSet.alphanumerics.contains(scalar)) ? 1 : 0)
        }
        guard meaningfulCount >= 1 else { return nil }

        // Reject obvious degenerate repetition (e.g. "的的的的" or "哈哈哈哈")
        if isDegenerateRepetition(result) {
            return nil
        }

        return result
    }

    // MARK: - Helpers

    private static func isHanScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }

    private static func stripThinkingBlocks(_ input: String) -> String {
        var text = input
        while let start = text.range(of: "<think>") {
            if let end = text.range(of: "</think>", range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
            } else {
                // Unclosed <think> block: discard from <think> onwards
                text.removeSubrange(start.lowerBound..<text.endIndex)
                break
            }
        }
        return text
    }

    private static func stripContextTailEcho(output: String, context: String) -> String {
        guard !context.isEmpty, !output.isEmpty else { return output }
        let maxOverlap = min(8, min(context.count, output.count - 1))
        guard maxOverlap >= 2 else { return output }

        for len in stride(from: maxOverlap, through: 2, by: -1) {
            let tail = String(context.suffix(len))
            if output.hasPrefix(tail) {
                return String(output.dropFirst(len))
            }
        }
        return output
    }

    private static func isDegenerateRepetition(_ text: String) -> Bool {
        let chars = Array(text)
        guard chars.count >= 4 else { return false }

        // 4 identical characters in a row
        var run = 1
        for i in 1..<chars.count {
            if chars[i] == chars[i - 1] {
                run += 1
                if run >= 4 { return true }
            } else {
                run = 1
            }
        }

        // 2-character unit repeated 3+ times (e.g., "这个这个这个")
        if chars.count >= 6 {
            for i in 0...(chars.count - 6) {
                if chars[i] == chars[i + 2] && chars[i + 1] == chars[i + 3] &&
                   chars[i] == chars[i + 4] && chars[i + 1] == chars[i + 5] {
                    return true
                }
            }
        }

        return false
    }
}
