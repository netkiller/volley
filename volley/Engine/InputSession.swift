//
//  InputSession.swift
//  volley
//
//  Testable composing buffer supporting both sequential Shuangpin input and
//  simultaneous chorded (并击) tokens, pagination, incremental commit,
//  and automatic user frequency/phrase learning.
//

import Foundation

public nonisolated struct CommitResult: Equatable, Sendable {
    public let committedText: String
    public let hasRemainingComposition: Bool
}

public nonisolated final class InputSession {
    public var inputMode: VolleyInputMode
    public var scheme: ShuangpinScheme
    public var pageSize: Int
    public let maxBufferLength: Int
    public var enableUserLearning: Bool
    public var enableAutoLearnPhrase: Bool
    public var enableChordAutoReorder: Bool
    private let engine: CandidateEngine

    private var tokens: [InputToken] = []
    public private(set) var parseResult: ShuangpinParseResult = Shuangpin.parse("")
    public private(set) var candidates: [Candidate] = []
    public private(set) var selectedIndex: Int = 0

    private var accumulatedPinyins: [String] = []
    private var accumulatedWords: [String] = []
    private var accumulatedUndoTokens: [UserLexiconUndoToken] = []
    private var lastCommitUndoState: (tokens: [UserLexiconUndoToken], remainingChars: Int, timestamp: TimeInterval)? = nil

    public init(
        engine: CandidateEngine,
        inputMode: VolleyInputMode = .shuangpin,
        scheme: ShuangpinScheme = .microsoft,
        pageSize: Int = 5,
        maxBufferLength: Int = 64,
        enableUserLearning: Bool = true,
        enableAutoLearnPhrase: Bool = true,
        enableChordAutoReorder: Bool = true
    ) {
        self.engine = engine
        self.inputMode = inputMode
        self.scheme = scheme
        self.pageSize = pageSize
        self.maxBufferLength = maxBufferLength
        self.enableUserLearning = enableUserLearning
        self.enableAutoLearnPhrase = enableAutoLearnPhrase
        self.enableChordAutoReorder = enableChordAutoReorder
    }

    public var rawBuffer: String {
        tokens.map(\.rawKeys).joined()
    }

    public var isComposing: Bool {
        !tokens.isEmpty
    }

    /// True when the composing buffer is at an even syllable boundary (ready for a new chord or syllable).
    public var isAtSyllableBoundary: Bool {
        rawBuffer.count % 2 == 0
    }

    /// Preedit text displayed above the candidates, automatically reflecting disambiguated chord pinyin.
    public var preeditText: String {
        let completeKeyCount = parseResult.completeSyllables.reduce(0) { $0 + $1.rawKeys.count }
        if let top = candidates.first,
           !top.pinyin.isEmpty,
           top.consumedKeyCount >= completeKeyCount,
           completeKeyCount > 0 {
            if let trailing = parseResult.syllables.last, !trailing.isComplete {
                if top.consumedKeyCount == rawBuffer.count {
                    return top.pinyin
                }
                return top.pinyin + " " + trailing.displayText
            }
            return top.pinyin
        }
        return parseResult.preeditText
    }

    public var currentPage: Int {
        guard !candidates.isEmpty else { return 0 }
        return selectedIndex / pageSize
    }

    public var totalPages: Int {
        guard !candidates.isEmpty else { return 1 }
        return (candidates.count + pageSize - 1) / pageSize
    }

    public var highlightedIndexInPage: Int {
        guard !candidates.isEmpty else { return 0 }
        return selectedIndex % pageSize
    }

    public var pageCandidates: [Candidate] {
        guard !candidates.isEmpty else { return [] }
        let start = currentPage * pageSize
        let end = min(start + pageSize, candidates.count)
        return Array(candidates[start..<end])
    }

    public func appendKey(_ key: Character) {
        guard rawBuffer.count < maxBufferLength else { return }
        lastCommitUndoState = nil
        tokens.append(InputToken(rawKeys: String(key).lowercased(), isChord: false))
        recompute()
    }

    /// Append a simultaneous 2-key chord (并击). Only allowed in Shuangpin mode;
    /// in Quanpin mode, keys are always appended sequentially.
    public func appendChord(_ first: Character, _ second: Character, prioritizeByFrequency: Bool = true) {
        guard inputMode == .shuangpin else {
            appendKey(first)
            appendKey(second)
            return
        }
        guard rawBuffer.count + 2 <= maxBufferLength else { return }
        lastCommitUndoState = nil
        let pair = String([Character(first.lowercased()), Character(second.lowercased())])
        tokens.append(
            InputToken(
                rawKeys: pair,
                isChord: true,
                prioritizeByFrequency: prioritizeByFrequency
            )
        )
        recompute()
    }

    /// Upgrades the just-appended single sequential key into a simultaneous 2-key chord token synchronously.
    /// Returns true if upgraded; returns false if not in Shuangpin mode or the last token was not a 1-key sequential token.
    @discardableResult
    public func upgradeLastKeyToChord(_ second: Character, prioritizeByFrequency: Bool = true) -> Bool {
        guard inputMode == .shuangpin,
              let last = tokens.last,
              !last.isChord,
              last.rawKeys.count == 1,
              let first = last.rawKeys.first,
              rawBuffer.count + 1 <= maxBufferLength else {
            return false
        }
        let pair = String([first, Character(second.lowercased())])
        tokens[tokens.count - 1] = InputToken(
            rawKeys: pair,
            isChord: true,
            prioritizeByFrequency: prioritizeByFrequency
        )
        recompute()
        return true
    }

    public func deleteBackward() {
        guard !tokens.isEmpty else { return }
        // Deleting a 2-key chord removes the entire chorded syllable in one Backspace
        tokens.removeLast()
        if tokens.isEmpty {
            clear()
        } else {
            recompute()
        }
    }

    public func clear() {
        tokens.removeAll()
        parseResult = Shuangpin.parse("")
        candidates = []
        selectedIndex = 0
        accumulatedPinyins.removeAll()
        accumulatedWords.removeAll()
        accumulatedUndoTokens.removeAll()
    }

    /// Called when the user presses Backspace while idle (not composing).
    /// If the user deletes all characters of the just-committed word within 5 seconds,
    /// reverts its frequency record so accidental Space commits do not inflate wrong candidates.
    public func handleIdleBackspace(now: TimeInterval = Date().timeIntervalSince1970) {
        guard var state = lastCommitUndoState else { return }
        if (now - state.timestamp) > 5.0 {
            lastCommitUndoState = nil
            return
        }
        state.remainingChars -= 1
        if state.remainingChars <= 0 {
            for token in state.tokens.reversed() {
                engine.revertCommit(token)
            }
            lastCommitUndoState = nil
        } else {
            lastCommitUndoState = state
        }
    }

    public func clearLastCommitUndoState() {
        lastCommitUndoState = nil
    }

    public func moveSelectionLeft() {
        guard !candidates.isEmpty else { return }
        if selectedIndex > 0 {
            selectedIndex -= 1
        }
    }

    public func moveSelectionRight() {
        guard !candidates.isEmpty else { return }
        if selectedIndex + 1 < candidates.count {
            selectedIndex += 1
        }
    }

    public func moveSelection(by delta: Int) {
        guard !candidates.isEmpty else { return }
        selectedIndex = min(max(0, selectedIndex + delta), candidates.count - 1)
    }

    public func select(index: Int) {
        guard !candidates.isEmpty else { return }
        selectedIndex = min(max(0, index), candidates.count - 1)
    }

    public func previousPage() {
        guard !candidates.isEmpty else { return }
        let targetPage = max(0, currentPage - 1)
        selectedIndex = targetPage * pageSize
    }

    public func nextPage() {
        guard !candidates.isEmpty else { return }
        let targetPage = min(totalPages - 1, currentPage + 1)
        selectedIndex = targetPage * pageSize
    }

    public func commitHighlightedCandidate() -> CommitResult {
        guard isComposing else {
            return CommitResult(committedText: "", hasRemainingComposition: false)
        }
        guard !candidates.isEmpty else {
            let raw = rawBuffer
            clear()
            return CommitResult(committedText: raw, hasRemainingComposition: false)
        }
        return commitCandidate(atAbsoluteIndex: selectedIndex)
    }

    public func commitCandidate(atPageIndex pageIndex: Int) -> CommitResult? {
        let absIndex = currentPage * pageSize + pageIndex
        guard absIndex >= 0, absIndex < candidates.count else {
            return nil
        }
        return commitCandidate(atAbsoluteIndex: absIndex)
    }

    public func commitCandidate(atIndex absoluteIndex: Int) -> CommitResult? {
        guard absoluteIndex >= 0, absoluteIndex < candidates.count else {
            return nil
        }
        return commitCandidate(atAbsoluteIndex: absoluteIndex)
    }

    public func commitRawBuffer() -> CommitResult {
        let raw = rawBuffer
        clear()
        return CommitResult(committedText: raw, hasRemainingComposition: false)
    }

    private func commitCandidate(atAbsoluteIndex index: Int) -> CommitResult {
        let candidate = candidates[index]
        let totalLen = rawBuffer.count
        let consume = min(candidate.consumedKeyCount, totalLen)
        let promoteToTop = (index > 0)

        if enableUserLearning, !candidate.pinyin.isEmpty {
            if let token = engine.recordCommit(
                pinyin: candidate.pinyin,
                word: candidate.text,
                promoteToTop: promoteToTop
            ) {
                accumulatedUndoTokens.append(token)
            }
            accumulatedPinyins.append(candidate.pinyin)
            accumulatedWords.append(candidate.text)
        }

        if consume >= totalLen {
            if enableUserLearning, enableAutoLearnPhrase, accumulatedWords.count >= 2 {
                let fullPinyin = accumulatedPinyins.joined(separator: " ")
                let fullWord = accumulatedWords.joined()
                if let token = engine.recordCommit(pinyin: fullPinyin, word: fullWord) {
                    accumulatedUndoTokens.append(token)
                }
            }
            let committedCharCount = accumulatedWords.joined().count
            let undoTokens = accumulatedUndoTokens
            clear()
            if !undoTokens.isEmpty, committedCharCount > 0 {
                lastCommitUndoState = (
                    tokens: undoTokens,
                    remainingChars: committedCharCount,
                    timestamp: Date().timeIntervalSince1970
                )
            } else {
                lastCommitUndoState = nil
            }
            return CommitResult(committedText: candidate.text, hasRemainingComposition: false)
        } else {
            dropLeadingKeys(consume)
            recompute()
            return CommitResult(committedText: candidate.text, hasRemainingComposition: true)
        }
    }

    private func dropLeadingKeys(_ count: Int) {
        var remaining = count
        while remaining > 0, !tokens.isEmpty {
            let first = tokens[0]
            if first.rawKeys.count <= remaining {
                remaining -= first.rawKeys.count
                tokens.removeFirst()
            } else {
                let leftover = String(first.rawKeys.dropFirst(remaining))
                tokens[0] = InputToken(rawKeys: leftover, isChord: false)
                remaining = 0
            }
        }
    }

    private func recompute() {
        guard !tokens.isEmpty else {
            clear()
            return
        }
        let result: (parse: ShuangpinParseResult, candidates: [Candidate])
        switch inputMode {
        case .shuangpin:
            result = engine.candidates(
                forTokens: tokens,
                scheme: scheme,
                allowChordAutoReorder: enableChordAutoReorder,
                maxCount: 90,
                useUserMemory: enableUserLearning
            )
        case .quanpin:
            result = engine.candidates(
                forQuanpin: rawBuffer,
                maxCount: 90,
                useUserMemory: enableUserLearning
            )
        }
        parseResult = result.parse
        candidates = result.candidates
        selectedIndex = 0
    }
}
