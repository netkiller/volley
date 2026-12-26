//
//  VolleyInputController.swift
//  volley
//
//  InputMethodKit controller for Volley 速录.
//  All handled keyDown events update markedText/insertText SYNCHRONOUSLY so
//  browsers, Electron, WebViews, and native macOS apps never duplicate keystrokes.
//

import AppKit
import Carbon
import Foundation
import InputMethodKit

@objc(VolleyInputController)
final class VolleyInputController: IMKInputController {
    private static let notFoundRange = NSRange(location: NSNotFound, length: NSNotFound)

    /// Inter-key threshold (ms) below which a 2-key chord is treated as strictly simultaneous
    /// and ambiguous pairs compete purely by user/corpus frequency.
    private static let strictSimultaneousThresholdMs: Double = 35.0

    private lazy var session: InputSession? = {
        guard let engine = VolleyEngineProvider.shared.candidateEngine else { return nil }
        let settings = VolleySettings.shared
        return InputSession(
            engine: engine,
            inputMode: settings.inputMode,
            scheme: settings.shuangpinScheme,
            pageSize: settings.pageSize,
            enableUserLearning: settings.enableUserLearning,
            enableAutoLearnPhrase: settings.enableAutoLearnPhrase,
            enableChordAutoReorder: settings.inputMode == .shuangpin && settings.enableChordAutoReorder
        )
    }()

    private let punctuationMapper = PunctuationMapper()

    // Manual English override (via menu, intercepted Caps Lock, or optional Shift tap) when hardware Caps Lock is OFF
    private static var manualEnglishMode: Bool = false
    /// When true, manual English mode emits uppercase letters (for Caps Lock "大写英文" mode without hardware Caps Lock).
    private static var manualEnglishUppercase: Bool = false

    // Tracks last observed Caps Lock (.capsLock) state & synthetic-OFF suppression for fallback reset
    private var lastCapsLockOn: Bool = false
    private var suppressFallbackCapsOffUntilNs: UInt64 = 0

    // Optional Shift-tap detection state
    private var shiftPressedAlone: Bool = false
    private var shiftPressTimestamp: TimeInterval = 0

    // HID-remapped Caps Lock (Right Control, keyCode 62) standalone-tap detection state
    private var rightControlPressedAlone: Bool = false
    private var rightControlPressTimestamp: TimeInterval = 0

    // Synchronous chord tracking: records the 1st key of a new syllable (already shown in markedText!)
    private var lastChordCandidateKey: Character? = nil
    private var lastChordCandidateTimestamp: TimeInterval = 0

    // Pending leading `;` (already shown synchronously in markedText so browsers never duplicate it!)
    private var hasPendingLeadingSemicolon: Bool = false
    private var pendingSemicolonTimestamp: TimeInterval = 0
    private var pendingSemicolonTimer: DispatchWorkItem? = nil

    // Local AI sentence continuation state (strictly async, never blocks keystrokes)
    private let completionContextBuffer = CompletionContextBuffer()
    private var activeCompletionText: String? = nil
    private var completionDebounceWorkItem: DispatchWorkItem? = nil
    private var completionTask: Task<Void, Never>? = nil
    private var completionRequestSerial: UInt64 = 0

    // English mode word prediction state (direct commit; supports 5 × 4 expanded grid with SQL/Java/Python/... packs)
    private var englishWordBuffer: String = ""
    private var englishWordIsMarked: Bool = false
    private var lastEnglishCursorLocation: Int? = nil
    private var lastEnglishKeystrokeTime: TimeInterval = 0
    private var activeEnglishPredictions: [EnglishPrediction] = []
    private var activeEnglishPackTerms: [String] = []
    private var highlightedEnglishIndex: Int = 0
    private var isEnglishGridExpanded: Bool = false
    private var activeEnglishTab: EnglishPredictionPanelTab = .predictions

    // Tracks last physical keyboard & role for multi-keyboard switching feedback
    private var lastActiveKeyboardDeviceID: String? = nil
    private var lastActiveKeyboardRole: KeyboardInputRole? = nil

    // Tracks whether the Chinese candidate bar is expanded downward into a 5 × N matrix (and active right-rail tab)
    private var isCandidateGridExpanded: Bool = false
    private var activeExpandedTab: CandidatePanelTab = .candidates
    private var selectedSymbolIndex: Int = 0

    private func resetExpandedCandidateState() {
        isCandidateGridExpanded = false
        activeExpandedTab = .candidates
        selectedSymbolIndex = 0
    }

    private func commitUnicodeSymbol(_ symbol: String, session: InputSession, client: IMKTextInput) {
        clearChordTracking()
        resetExpandedCandidateState()
        session.clear()
        clearMarkedText(client: client)
        CandidatePanelController.shared.hide()
        insertCommittedText(symbol, client: client)
        completionContextBuffer.append(symbol)
    }

    // MARK: - Mode & Settings Helpers

    private func isCapsLockOn(from event: NSEvent? = nil) -> Bool {
        if let event {
            return event.modifierFlags.contains(.capsLock)
        }
        return NSEvent.modifierFlags.contains(.capsLock)
    }

    private func isCurrentlyInEnglishMode(event: NSEvent? = nil) -> Bool {
        if isCapsLockOn(from: event) {
            return true
        }
        return Self.manualEnglishMode
    }

    private func syncSessionSettings(_ session: InputSession) {
        let settings = VolleySettings.shared
        session.inputMode = settings.inputMode
        session.scheme = settings.shuangpinScheme
        session.pageSize = settings.pageSize
        session.enableUserLearning = settings.enableUserLearning
        session.enableAutoLearnPhrase = settings.enableAutoLearnPhrase
        session.enableChordAutoReorder = (settings.inputMode == .shuangpin) && settings.enableChordAutoReorder
        if settings.inputMode != .shuangpin {
            clearChordTracking()
            clearPendingSemicolonState()
        }
    }

    // MARK: - Chord Tracking Helpers

    private func clearChordTracking() {
        lastChordCandidateKey = nil
        lastChordCandidateTimestamp = 0
    }

    private func cancelPendingSemicolonTimer() {
        pendingSemicolonTimer?.cancel()
        pendingSemicolonTimer = nil
    }

    private func clearPendingSemicolonState() {
        cancelPendingSemicolonTimer()
        hasPendingLeadingSemicolon = false
        pendingSemicolonTimestamp = 0
    }

    /// Commits a marked leading `;` as Chinese punctuation `；` when no compatible chord key arrived in time.
    private func flushPendingLeadingSemicolon(session: InputSession, client: IMKTextInput) {
        guard hasPendingLeadingSemicolon else { return }
        clearPendingSemicolonState()

        if session.isComposing {
            commitAllAndAppend(punctuation: "；", session: session, client: client)
        } else {
            insertCommittedText("；", client: client)
        }
    }

    private func beginPendingLeadingSemicolon(timestamp: TimeInterval, session: InputSession, client: IMKTextInput) {
        clearChordTracking()
        cancelPendingSemicolonTimer()
        hasPendingLeadingSemicolon = true
        pendingSemicolonTimestamp = timestamp

        // SYNCHRONOUSLY set markedText so Chromium/Electron/WebKit knows IME handled `;`!
        let marked = session.isComposing ? (session.preeditText + "；") : "；"
        setMarkedText(marked, client: client)

        let windowSec = Double(VolleySettings.shared.chordWindowMs) / 1000.0
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.hasPendingLeadingSemicolon,
                  let activeSession = self.session,
                  let activeClient = self.client() as? IMKTextInput else {
                self?.clearPendingSemicolonState()
                return
            }
            self.flushPendingLeadingSemicolon(session: activeSession, client: activeClient)
        }
        pendingSemicolonTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + windowSec, execute: work)
    }

    // MARK: - Local AI Completion Helpers

    private func dismissAICompletion() {
        completionRequestSerial &+= 1
        completionDebounceWorkItem?.cancel()
        completionDebounceWorkItem = nil
        completionTask?.cancel()
        completionTask = nil
        activeCompletionText = nil
        CompletionPanelController.shared.hide()
    }

    private func readContextBeforeCursor(client: IMKTextInput) -> String {
        let selected = client.selectedRange()
        if selected.location != NSNotFound && selected.location > 0 && selected.length == 0 {
            let maxLookback = 200
            let start = max(0, selected.location - maxLookback)
            let length = selected.location - start
            if length > 0,
               let attr = client.attributedSubstring(from: NSRange(location: start, length: length)),
               !attr.string.isEmpty {
                return attr.string
            }
        }
        return completionContextBuffer.text
    }

    private func recordCommitAndMaybeScheduleAI(_ text: String, client: IMKTextInput, triggerAI: Bool) {
        completionContextBuffer.append(text)
        guard triggerAI else { return }

        let settings = VolleySettings.shared
        guard settings.enableAICompletion,
              !isCurrentlyInEnglishMode(),
              !IsSecureEventInputEnabled(),
              settings.activeLLMModelURL != nil else {
            return
        }

        scheduleAICompletion(client: client)
    }

    private func scheduleAICompletion(client: IMKTextInput) {
        dismissAICompletion()

        let settings = VolleySettings.shared
        guard settings.enableAICompletion,
              let modelURL = settings.activeLLMModelURL,
              !IsSecureEventInputEnabled() else {
            return
        }

        let serial = completionRequestSerial
        let debounceSec = Double(settings.llmDebounceMs) / 1000.0
        let maxChars = settings.llmMaxChars
        let isBaseModel = settings.activeLLMIsBaseModel
        let acceptBadge = settings.llmAcceptKey.shortBadge

        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.completionRequestSerial == serial,
                  let activeSession = self.session,
                  !activeSession.isComposing,
                  !self.hasPendingLeadingSemicolon,
                  !self.isCurrentlyInEnglishMode(),
                  !IsSecureEventInputEnabled(),
                  let activeClient = self.client() as? IMKTextInput else {
                return
            }

            let rawContext = self.readContextBeforeCursor(client: activeClient)
            guard let usableContext = CompletionEngine.extractUsableContext(from: rawContext) else {
                return
            }

            let prompt = CompletionEngine.buildPrompt(context: usableContext, isBaseModel: isBaseModel)
            let maxTokens = CompletionEngine.recommendedMaxTokens(forMaxChars: maxChars)

            self.completionTask = Task { @MainActor [weak self] in
                guard let response = await LocalLLMServerManager.shared.complete(
                    prompt: prompt,
                    maxTokens: maxTokens,
                    stopSequences: CompletionEngine.defaultStopSequences,
                    modelURL: modelURL
                ) else {
                    return
                }
                guard let self,
                      !Task.isCancelled,
                      self.completionRequestSerial == serial,
                      let currentSession = self.session,
                      !currentSession.isComposing,
                      !self.hasPendingLeadingSemicolon,
                      !self.isCurrentlyInEnglishMode(),
                      let currentClient = self.client() as? IMKTextInput else {
                    return
                }
                guard let suggestion = CompletionEngine.sanitize(
                    rawOutput: response.text,
                    context: usableContext,
                    maxChars: maxChars,
                    tokenProbabilities: response.tokenProbabilities
                ) else {
                    return
                }

                self.activeCompletionText = suggestion
                let cursorRect = self.currentCursorRect(for: currentClient)
                CompletionPanelController.shared.show(
                    suggestion: suggestion,
                    acceptBadge: acceptBadge,
                    cursorRect: cursorRect,
                    onAccept: { [weak self] in
                        guard let self,
                              let textToInsert = self.activeCompletionText,
                              let targetClient = self.client() as? IMKTextInput else {
                            return
                        }
                        self.dismissAICompletion()
                        self.insertCommittedText(textToInsert, client: targetClient)
                        self.completionContextBuffer.append(textToInsert)
                    },
                    onDismiss: { [weak self] in
                        self?.dismissAICompletion()
                    }
                )
            }
        }
        completionDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounceSec, execute: work)
    }

    // MARK: - English Word Prediction Helpers

    private func dismissEnglishPredictions(clearBuffer: Bool = true) {
        if clearBuffer {
            englishWordBuffer.removeAll(keepingCapacity: true)
            englishWordIsMarked = false
            lastEnglishCursorLocation = nil
        }
        activeEnglishPredictions.removeAll(keepingCapacity: true)
        activeEnglishPackTerms.removeAll(keepingCapacity: true)
        highlightedEnglishIndex = 0
        isEnglishGridExpanded = false
        activeEnglishTab = .predictions
        EnglishPredictionPanelController.shared.hide()
    }

    private func commitMarkedEnglishWordIfNeeded(client: IMKTextInput?, recordForLearning: Bool) {
        if recordForLearning {
            recordCompletedEnglishWordIfEligible()
        }
        let wordToCommit = englishWordIsMarked ? englishWordBuffer : ""
        dismissEnglishPredictions(clearBuffer: true)
        if !wordToCommit.isEmpty, let client {
            insertCommittedText(wordToCommit, client: client)
        }
    }

    private func recordCompletedEnglishWordIfEligible() {
        let settings = VolleySettings.shared
        guard settings.enableUserLearning,
              !IsSecureEventInputEnabled(),
              englishWordBuffer.count >= 3 else {
            return
        }
        VolleyEngineProvider.shared.englishPredictor?.recordWordCommit(
            englishWordBuffer,
            isAcceptedPrediction: false,
            allowNewWord: settings.enableAutoLearnPhrase
        )
    }

    private func isEnglishWordBoundaryKey(keyCode: UInt16, characters: String?) -> Bool {
        // Space (49), Return (36), Keypad Enter (76), Tab (48)
        if keyCode == 49 || keyCode == 36 || keyCode == 76 || keyCode == 48 {
            return true
        }
        guard let chars = characters, chars.count == 1, let ch = chars.first else {
            return false
        }
        let boundaryPunct: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "\"", "'", "/", "-"]
        return boundaryPunct.contains(ch)
    }

    private func acceptEnglishPrediction(at index: Int, client: IMKTextInput) {
        guard index >= 0 && index < activeEnglishPredictions.count else {
            commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: false)
            return
        }
        let pred = activeEnglishPredictions[index]
        let wasMarked = englishWordIsMarked
        dismissEnglishPredictions(clearBuffer: true)
        let textToInsert = wasMarked ? pred.word : pred.completionSuffix
        if !textToInsert.isEmpty {
            insertCommittedText(textToInsert, client: client)
        }
        let settings = VolleySettings.shared
        if settings.enableUserLearning && !IsSecureEventInputEnabled() {
            VolleyEngineProvider.shared.englishPredictor?.recordWordCommit(
                pred.word,
                isAcceptedPrediction: true,
                allowNewWord: settings.enableAutoLearnPhrase
            )
        }
    }

    private func acceptEnglishPackTerm(_ term: String, client: IMKTextInput) {
        let typedPrefix = englishWordBuffer
        let wasMarked = englishWordIsMarked
        dismissEnglishPredictions(clearBuffer: true)

        if wasMarked || typedPrefix.isEmpty {
            insertCommittedText(term, client: client)
        } else if term.hasPrefix(typedPrefix) {
            let suffix = String(term.dropFirst(typedPrefix.count))
            if !suffix.isEmpty {
                insertCommittedText(suffix, client: client)
            }
        } else {
            let prefixUTF16Len = (typedPrefix as NSString).length
            let selected = client.selectedRange()
            if selected.location != NSNotFound,
               selected.length == 0,
               selected.location >= prefixUTF16Len {
                let replaceRange = NSRange(location: selected.location - prefixUTF16Len, length: prefixUTF16Len)
                if let before = client.attributedSubstring(from: replaceRange)?.string,
                   before == typedPrefix {
                    client.insertText(term, replacementRange: replaceRange)
                } else if term.lowercased().hasPrefix(typedPrefix.lowercased()) {
                    insertCommittedText(String(term.dropFirst(typedPrefix.count)), client: client)
                } else {
                    insertCommittedText(term, client: client)
                }
            } else if term.lowercased().hasPrefix(typedPrefix.lowercased()) {
                insertCommittedText(String(term.dropFirst(typedPrefix.count)), client: client)
            } else {
                insertCommittedText(term, client: client)
            }
        }

        let settings = VolleySettings.shared
        if settings.enableUserLearning && !IsSecureEventInputEnabled() {
            VolleyEngineProvider.shared.englishPredictor?.recordWordCommit(
                term,
                isAcceptedPrediction: true,
                allowNewWord: settings.enableAutoLearnPhrase
            )
        }
    }

    private func acceptActiveEnglishItem(at index: Int, client: IMKTextInput) {
        if isEnglishGridExpanded, case .pack = activeEnglishTab {
            guard index >= 0 && index < activeEnglishPackTerms.count else { return }
            acceptEnglishPackTerm(activeEnglishPackTerms[index], client: client)
        } else {
            acceptEnglishPrediction(at: index, client: client)
        }
    }

    private func activeEnglishItemCount() -> Int {
        let cols = max(1, VolleySettings.shared.pageSize)
        if isEnglishGridExpanded {
            if case .pack = activeEnglishTab {
                return activeEnglishPackTerms.count
            }
            return activeEnglishPredictions.count
        }
        return min(activeEnglishPredictions.count, cols)
    }

    /// Maps macOS ANSI top-row digit keys 1–9 to 0-based English prediction column indices.
    private static func englishPredictionDigitIndex(forKeyCode keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18: return 0 // 1
        case 19: return 1 // 2
        case 20: return 2 // 3
        case 21: return 3 // 4
        case 23: return 4 // 5
        case 22: return 5 // 6
        case 26: return 6 // 7
        case 28: return 7 // 8
        case 25: return 8 // 9
        default: return nil
        }
    }

    private func acceptActiveEnglishItemFromTap(at index: Int) {
        if isEnglishGridExpanded, case .pack = activeEnglishTab {
            guard index >= 0 && index < activeEnglishPackTerms.count else { return }
            let term = activeEnglishPackTerms[index]
            DispatchQueue.main.async { [weak self] in
                guard let self, let activeClient = self.client() else { return }
                self.acceptEnglishPackTerm(term, client: activeClient)
            }
        } else {
            guard index >= 0 && index < activeEnglishPredictions.count else { return }
            let pred = activeEnglishPredictions[index]
            dismissEnglishPredictions(clearBuffer: true)
            DispatchQueue.main.async { [weak self] in
                guard let self, let activeClient = self.client() else { return }
                if !pred.completionSuffix.isEmpty {
                    self.insertCommittedText(pred.completionSuffix, client: activeClient)
                }
                let settings = VolleySettings.shared
                if settings.enableUserLearning && !IsSecureEventInputEnabled() {
                    VolleyEngineProvider.shared.englishPredictor?.recordWordCommit(
                        pred.word,
                        isAcceptedPrediction: true,
                        allowNewWord: settings.enableAutoLearnPhrase
                    )
                }
            }
        }
    }

    private func refreshEnglishPredictionsForExpandedMode() {
        let settings = VolleySettings.shared
        guard let predictor = VolleyEngineProvider.shared.englishPredictor,
              englishWordBuffer.count >= 2 else { return }
        let limit = isEnglishGridExpanded ? 90 : max(1, settings.pageSize)
        activeEnglishPredictions = predictor.predictions(
            forPrefix: englishWordBuffer,
            limit: limit,
            useUserMemory: settings.enableUserLearning
        )
    }

    /// Global CGEventTap handler for:
    /// 1) Direct (non-marked) English word prediction (Tab/Esc/Up/Down while bar is visible)
    /// 2) Local AI continuation capsule (Accept key / Esc while visible) and stale-context reset
    ///    on Return/arrows/shortcuts in apps like WeChat/Chrome/VS Code that don't forward them to IMK.
    private func handleDirectEnglishPredictionTapKeyDown(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        let hasCmdCtrlOpt = !modifiers.intersection([.command, .control, .option]).isEmpty
        let hasShift = modifiers.contains(.shift)

        let shouldPassThroughTab = TerminalAppDetector.shared.shouldPassThroughTab(
            includeIDEs: VolleySettings.shared.passThroughTabInIDEs
        )

        // 1. Active AI continuation capsule interception
        if let suggestion = activeCompletionText, !suggestion.isEmpty {
            let acceptKeyCode = VolleySettings.shared.llmAcceptKey.keyCode
            if !hasCmdCtrlOpt && !hasShift && keyCode == acceptKeyCode {
                // Never hijack Tab inside terminals or IDEs (preserve shell / IDE code completion & indent)
                if keyCode == 48 && shouldPassThroughTab {
                    dismissAICompletion()
                    return false
                }
                dismissAICompletion()
                DispatchQueue.main.async { [weak self] in
                    guard let self, let activeClient = self.client() else { return }
                    self.insertCommittedText(suggestion, client: activeClient)
                    self.completionContextBuffer.append(suggestion)
                }
                return true
            }
            if !hasCmdCtrlOpt && keyCode == 53 { // Esc dismisses AI capsule
                dismissAICompletion()
                return true
            }
            // Any other key cancels the stale AI capsule (and resets context on Return/arrows/shortcuts)
            dismissAICompletion()
        }

        // Keep fallback AI context buffer clean across Return / navigation / shortcuts even when IMK doesn't see them
        if !completionContextBuffer.text.isEmpty {
            if hasCmdCtrlOpt || keyCode == 36 || keyCode == 76
                || keyCode == 123 || keyCode == 124 || keyCode == 125 || keyCode == 126
                || keyCode == 115 || keyCode == 119 || keyCode == 116 || keyCode == 121 {
                completionContextBuffer.clear()
            }
        }

        // 2. Direct (non-marked) English word prediction & expanded SQL/Java/Python/... panel
        let panelVisible = EnglishPredictionPanelController.shared.isVisible
        guard !englishWordBuffer.isEmpty || !activeEnglishPredictions.isEmpty || panelVisible else {
            return false
        }

        if hasCmdCtrlOpt {
            dismissEnglishPredictions(clearBuffer: true)
            return false
        }

        let itemCount = activeEnglishItemCount()
        let cols = max(1, VolleySettings.shared.pageSize)
        let pageStep = cols * EnglishPredictionViewModel.expandedVisibleRows

        // Top-row number keys: 1..pageSize in active row when expanded; 1..pageSize in single-row bar when collapsed
        if !hasShift,
           itemCount > 0,
           let digitIdx = Self.englishPredictionDigitIndex(forKeyCode: keyCode) {
            if isEnglishGridExpanded {
                if digitIdx < cols {
                    let rowStart = (highlightedEnglishIndex / cols) * cols
                    let target = rowStart + digitIdx
                    if target < itemCount {
                        acceptActiveEnglishItemFromTap(at: target)
                        return true
                    }
                }
            } else if digitIdx < itemCount {
                acceptActiveEnglishItemFromTap(at: digitIdx)
                return true
            }
        }

        switch keyCode {
        case 48: // Tab -> pass through in terminals/IDEs for shell/code completion & indent; commit elsewhere
            if shouldPassThroughTab {
                dismissEnglishPredictions(clearBuffer: true)
                return false
            }
            if !hasShift && itemCount > 0 {
                let idx = min(max(highlightedEnglishIndex, 0), itemCount - 1)
                acceptActiveEnglishItemFromTap(at: idx)
                return true
            }
            dismissEnglishPredictions(clearBuffer: true)
            return false

        case 53: // Esc -> close prediction bar while keeping already-committed letters untouched
            if itemCount > 0 || panelVisible {
                dismissEnglishPredictions(clearBuffer: true)
                return true
            }
            dismissEnglishPredictions(clearBuffer: true)
            return false

        case 125: // Down Arrow -> expand into 5×4 matrix, or move down 1 row in matrix
            if !hasShift && (itemCount > 0 || panelVisible) {
                if isEnglishGridExpanded {
                    if itemCount > 0 {
                        highlightedEnglishIndex = min(itemCount - 1, highlightedEnglishIndex + cols)
                    }
                } else {
                    isEnglishGridExpanded = true
                    activeEnglishTab = .predictions
                    refreshEnglishPredictionsForExpandedMode()
                    let expandedCount = activeEnglishItemCount()
                    if highlightedEnglishIndex < cols && expandedCount > cols {
                        highlightedEnglishIndex = min(expandedCount - 1, highlightedEnglishIndex + cols)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, let activeClient = self.client() else { return }
                    self.showEnglishPredictionPanel(client: activeClient)
                }
                return true
            }
            dismissEnglishPredictions(clearBuffer: true)
            return false

        case 126: // Up Arrow -> move up 1 row in expanded matrix (collapse from row 0), else cycle single row
            if !hasShift && (itemCount > 0 || panelVisible) {
                if isEnglishGridExpanded {
                    if highlightedEnglishIndex < cols {
                        isEnglishGridExpanded = false
                        activeEnglishTab = .predictions
                        highlightedEnglishIndex = min(highlightedEnglishIndex, max(0, min(activeEnglishPredictions.count, cols) - 1))
                    } else {
                        highlightedEnglishIndex = max(0, highlightedEnglishIndex - cols)
                    }
                } else if itemCount > 0 {
                    highlightedEnglishIndex = (highlightedEnglishIndex - 1 + itemCount) % itemCount
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self, let activeClient = self.client() else { return }
                    self.showEnglishPredictionPanel(client: activeClient)
                }
                return true
            }
            dismissEnglishPredictions(clearBuffer: true)
            return false

        case 123: // Left Arrow -> move left in expanded matrix, else hide bar & pass through
            if !hasShift && isEnglishGridExpanded && itemCount > 0 {
                highlightedEnglishIndex = max(0, highlightedEnglishIndex - 1)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let activeClient = self.client() else { return }
                    self.showEnglishPredictionPanel(client: activeClient)
                }
                return true
            }
            dismissEnglishPredictions(clearBuffer: true)
            return false

        case 124: // Right Arrow -> move right in expanded matrix, else hide bar & pass through
            if !hasShift && isEnglishGridExpanded && itemCount > 0 {
                highlightedEnglishIndex = min(itemCount - 1, highlightedEnglishIndex + 1)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let activeClient = self.client() else { return }
                    self.showEnglishPredictionPanel(client: activeClient)
                }
                return true
            }
            dismissEnglishPredictions(clearBuffer: true)
            return false

        case 27, 33: // `-` or `[` -> page up 5 rows when expanded
            if !hasShift && isEnglishGridExpanded && itemCount > 0 {
                highlightedEnglishIndex = max(0, highlightedEnglishIndex - pageStep)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let activeClient = self.client() else { return }
                    self.showEnglishPredictionPanel(client: activeClient)
                }
                return true
            }
            return false

        case 24, 30: // `=` or `]` -> page down 5 rows when expanded
            if !hasShift && isEnglishGridExpanded && itemCount > 0 {
                highlightedEnglishIndex = min(itemCount - 1, highlightedEnglishIndex + pageStep)
                DispatchQueue.main.async { [weak self] in
                    guard let self, let activeClient = self.client() else { return }
                    self.showEnglishPredictionPanel(client: activeClient)
                }
                return true
            }
            return false

        case 36, 76: // Return / Keypad Enter -> commit highlighted item when expanded, else pass through
            if isEnglishGridExpanded && itemCount > 0 {
                let idx = min(max(highlightedEnglishIndex, 0), itemCount - 1)
                acceptActiveEnglishItemFromTap(at: idx)
                return true
            }
            recordCompletedEnglishWordIfEligible()
            dismissEnglishPredictions(clearBuffer: true)
            return false

        case 51: // Backspace -> let app delete character natively, mutate buffer synchronously to avoid typing races
            if !englishWordBuffer.isEmpty {
                englishWordBuffer.removeLast()
            }
            if let loc = lastEnglishCursorLocation, loc > 0 {
                lastEnglishCursorLocation = loc - 1
            } else {
                lastEnglishCursorLocation = nil
            }
            if englishWordBuffer.count >= 2 || (isEnglishGridExpanded && activeEnglishTab != .predictions) {
                let expectedBuffer = englishWordBuffer
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
                    guard let self,
                          self.englishWordBuffer == expectedBuffer,
                          let activeClient = self.client() else { return }
                    self.refreshEnglishPredictions(client: activeClient)
                }
            } else {
                dismissEnglishPredictions(clearBuffer: englishWordBuffer.isEmpty)
            }
            return false

        case 49: // Space -> learn completed word, hide bar, pass through
            recordCompletedEnglishWordIfEligible()
            dismissEnglishPredictions(clearBuffer: true)
            return false

        case 115, 119, 116, 121, 117: // Home/End/PageUp/PageDown/Forward Delete -> hide bar, pass through
            dismissEnglishPredictions(clearBuffer: true)
            return false

        default:
            return false
        }
    }

    private func showEnglishPredictionPanel(client: IMKTextInput) {
        let packTabs = EnglishLexiconManager.shared.panelTabs()
        if isEnglishGridExpanded, case .pack(let packID) = activeEnglishTab {
            activeEnglishPackTerms = EnglishLexiconManager.shared.terms(
                forPackID: packID,
                matchingPrefix: englishWordBuffer
            )
        } else {
            activeEnglishPackTerms = []
        }

        let itemCount = activeEnglishItemCount()
        guard itemCount > 0 || (isEnglishGridExpanded && !packTabs.isEmpty) else {
            EnglishPredictionPanelController.shared.hide()
            return
        }

        let cols = max(1, VolleySettings.shared.pageSize)
        let passThroughTab = TerminalAppDetector.shared.shouldPassThroughTab(
            clientBundleID: client.bundleIdentifier(),
            includeIDEs: VolleySettings.shared.passThroughTabInIDEs
        )
        let cursorRect = currentCursorRect(for: client, isComposingMarkedText: englishWordIsMarked)
        EnglishPredictionPanelController.shared.update(
            typedPrefix: englishWordBuffer,
            predictions: activeEnglishPredictions,
            packTerms: activeEnglishPackTerms,
            packTabs: packTabs,
            pageSize: cols,
            highlightedIndex: highlightedEnglishIndex,
            isExpanded: isEnglishGridExpanded,
            activeTab: activeEnglishTab,
            showTabAcceptBadge: !passThroughTab,
            cursorRect: cursorRect,
            onSelectPredictionIndex: { [weak self] idx in
                guard let self, let activeClient = self.client() else { return }
                self.acceptEnglishPrediction(at: idx, client: activeClient)
            },
            onSelectPackTerm: { [weak self] term in
                guard let self, let activeClient = self.client() else { return }
                self.acceptEnglishPackTerm(term, client: activeClient)
            },
            onHoverIndex: { [weak self] idx in
                guard let self else { return }
                let count = self.activeEnglishItemCount()
                guard count > 0 else { return }
                let clamped = min(max(0, idx), count - 1)
                self.highlightedEnglishIndex = clamped
                EnglishPredictionPanelController.shared.updateHoveredSelection(index: clamped)
            },
            onSelectTab: { [weak self] newTab in
                guard let self, let activeClient = self.client() else { return }
                self.isEnglishGridExpanded = true
                self.activeEnglishTab = newTab
                self.highlightedEnglishIndex = 0
                if case .predictions = newTab {
                    self.refreshEnglishPredictionsForExpandedMode()
                }
                self.showEnglishPredictionPanel(client: activeClient)
            },
            onToggleExpanded: { [weak self] in
                guard let self, let activeClient = self.client() else { return }
                let pageCols = max(1, VolleySettings.shared.pageSize)
                if self.isEnglishGridExpanded {
                    self.isEnglishGridExpanded = false
                    self.activeEnglishTab = .predictions
                    self.highlightedEnglishIndex = min(self.highlightedEnglishIndex, max(0, min(self.activeEnglishPredictions.count, pageCols) - 1))
                } else {
                    self.isEnglishGridExpanded = true
                    self.activeEnglishTab = .predictions
                    self.refreshEnglishPredictionsForExpandedMode()
                }
                self.showEnglishPredictionPanel(client: activeClient)
            },
            onDismiss: { [weak self] in
                guard let self else { return }
                self.commitMarkedEnglishWordIfNeeded(client: self.client(), recordForLearning: false)
            }
        )
    }

    private func refreshEnglishPredictions(client: IMKTextInput) {
        let settings = VolleySettings.shared
        guard settings.enableEnglishPrediction,
              !IsSecureEventInputEnabled(),
              let predictor = VolleyEngineProvider.shared.englishPredictor else {
            dismissEnglishPredictions(clearBuffer: false)
            return
        }

        if isEnglishGridExpanded, case .pack = activeEnglishTab {
            highlightedEnglishIndex = 0
            showEnglishPredictionPanel(client: client)
            return
        }

        guard englishWordBuffer.count >= 2 else {
            dismissEnglishPredictions(clearBuffer: false)
            return
        }

        let preds = predictor.predictions(
            forPrefix: englishWordBuffer,
            limit: isEnglishGridExpanded ? 90 : max(1, settings.pageSize),
            useUserMemory: settings.enableUserLearning
        )
        guard !preds.isEmpty else {
            // If rapid Electron/WebView edits (Backspace/Return/cursor jump not forwarded to IMK)
            // left stale prefix characters in `englishWordBuffer`, re-sync from actual text before cursor
            // and retry once so predictions never silently stop appearing.
            if !englishWordIsMarked,
               englishWordBuffer.count >= 3,
               let actualToken = extractTrailingEnglishTokenBeforeCursor(client: client),
               actualToken != englishWordBuffer {
                englishWordBuffer = actualToken
                if actualToken.count >= 2 {
                    let retryPreds = predictor.predictions(
                        forPrefix: actualToken,
                        limit: isEnglishGridExpanded ? 90 : max(1, settings.pageSize),
                        useUserMemory: settings.enableUserLearning
                    )
                    if !retryPreds.isEmpty {
                        activeEnglishPredictions = retryPreds
                        highlightedEnglishIndex = 0
                        showEnglishPredictionPanel(client: client)
                        return
                    }
                }
            }
            dismissEnglishPredictions(clearBuffer: false)
            return
        }

        activeEnglishPredictions = preds
        highlightedEnglishIndex = 0
        showEnglishPredictionPanel(client: client)
    }

    // MARK: - IMKInputController Lifecycle

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        _ = TerminalAppDetector.shared
        SystemCapsLockSwitchManager.disableIfConfigured()
        SystemPerDocumentInputManager.disablePerDocumentSwitchIfConfigured()
        DefaultInputSourceKeeper.shared.noteVolleyActivated()
        MacroExecutionManager.shared.refreshPermissionAndTapIfNeeded()
        CapsLockHIDRemapper.shared.onVolleyServerActivated()
        shiftPressedAlone = false
        rightControlPressedAlone = false
        clearChordTracking()
        clearPendingSemicolonState()
        dismissAICompletion()
        dismissEnglishPredictions(clearBuffer: true)
        completionContextBuffer.clear()
        lastCapsLockOn = NSEvent.modifierFlags.contains(.capsLock)
        resetExpandedCandidateState()
        session?.clearLastCommitUndoState()
        CandidatePanelController.shared.hide()

        MacroExecutionManager.shared.activeIMKTextInserter = { [weak self] text in
            guard let self, let activeClient = self.client() as? IMKTextInput else {
                return false
            }
            self.commitActiveCompositionBeforeMacro(client: activeClient)
            self.insertCommittedText(text, client: activeClient)
            self.completionContextBuffer.append(text)
            return true
        }
        MacroExecutionManager.shared.activeEnglishPredictionKeyDownHandler = { [weak self] keyCode, modifiers in
            guard let self else { return false }
            return self.handleDirectEnglishPredictionTapKeyDown(keyCode: keyCode, modifiers: modifiers)
        }
        MacroExecutionManager.shared.activeCapsLockInterceptHandler = { [weak self] in
            guard let self else { return }
            self.toggleModeFromInterceptedCapsLock(client: self.client())
        }

        MorseKeyerManager.shared.activeIMKMarkedTextUpdater = { [weak self] marked in
            guard let self, let activeClient = self.client() as? IMKTextInput else {
                return false
            }
            self.setMarkedText(marked, client: activeClient)
            return true
        }
        MorseKeyerManager.shared.activeIMKCommitText = { [weak self] text in
            guard let self, let activeClient = self.client() as? IMKTextInput else {
                return false
            }
            self.insertCommittedText(text, client: activeClient)
            self.completionContextBuffer.append(text)
            return true
        }
        MorseKeyerManager.shared.activeIMKClearMarkedText = { [weak self] in
            guard let self, let activeClient = self.client() as? IMKTextInput else { return }
            self.clearMarkedText(client: activeClient)
        }
    }

    override func deactivateServer(_ sender: Any!) {
        MacroExecutionManager.shared.activeIMKTextInserter = nil
        MacroExecutionManager.shared.activeEnglishPredictionKeyDownHandler = nil
        MacroExecutionManager.shared.activeCapsLockInterceptHandler = nil
        MorseKeyerManager.shared.activeIMKMarkedTextUpdater = nil
        MorseKeyerManager.shared.activeIMKCommitText = nil
        MorseKeyerManager.shared.activeIMKClearMarkedText = nil
        MorseKeyerManager.shared.reset()
        clearChordTracking()
        dismissAICompletion()
        let textClient = (sender as? IMKTextInput) ?? self.client()
        commitMarkedEnglishWordIfNeeded(client: textClient, recordForLearning: true)
        completionContextBuffer.clear()
        if let session, let textClient {
            flushPendingLeadingSemicolon(session: session, client: textClient)
            if session.isComposing {
                let result = session.commitHighlightedCandidate()
                if !result.committedText.isEmpty {
                    insertCommittedText(result.committedText, client: textClient)
                }
                clearMarkedText(client: textClient)
            }
        } else {
            clearPendingSemicolonState()
            session?.clear()
        }
        shiftPressedAlone = false
        rightControlPressedAlone = false
        resetExpandedCandidateState()
        session?.clearLastCommitUndoState()
        CandidatePanelController.shared.hide()
        CapsLockHIDRemapper.shared.onVolleyServerDeactivated()
        super.deactivateServer(sender)
    }

    override func commitComposition(_ sender: Any!) {
        clearChordTracking()
        dismissAICompletion()
        let textClient = (sender as? IMKTextInput) ?? self.client()
        commitMarkedEnglishWordIfNeeded(client: textClient, recordForLearning: true)
        if let session, let textClient {
            flushPendingLeadingSemicolon(session: session, client: textClient)
        } else {
            clearPendingSemicolonState()
        }

        guard let session, session.isComposing else {
            resetExpandedCandidateState()
            CandidatePanelController.shared.hide()
            return
        }
        resetExpandedCandidateState()
        let result = session.commitHighlightedCandidate()
        session.clear()
        if let textClient {
            if !result.committedText.isEmpty {
                insertCommittedText(result.committedText, client: textClient)
            } else {
                clearMarkedText(client: textClient)
            }
        }
        CandidatePanelController.shared.hide()
    }

    override func recognizedEvents(_ sender: Any!) -> Int {
        let mask: NSEvent.EventTypeMask = [.keyDown, .flagsChanged]
        return Int(mask.rawValue)
    }

    override func menu() -> NSMenu! {
        let menu = NSMenu(title: "Volley 速录")
        menu.showsStateColumn = true

        let settingsItem = NSMenuItem(
            title: "偏好设置",
            action: #selector(showPreferences(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let inEnglish = isCurrentlyInEnglishMode()
        let modeTitle = inEnglish ? "切换到中文模式（当前：Volley 英文）" : "切换到 Volley 英文模式"
        let modeItem = NSMenuItem(
            title: modeTitle,
            action: #selector(toggleInputModeMenuAction(_:)),
            keyEquivalent: ""
        )
        modeItem.target = self
        menu.addItem(modeItem)

        let aiItem = NSMenuItem(
            title: "AI 续写",
            action: #selector(toggleAICompletionMenuAction(_:)),
            keyEquivalent: ""
        )
        aiItem.target = self
        aiItem.state = VolleySettings.shared.enableAICompletion ? .on : .off
        menu.addItem(aiItem)

        let macroItem = NSMenuItem(
            title: "宏定义",
            action: #selector(showMacroSettingsMenuAction(_:)),
            keyEquivalent: ""
        )
        macroItem.target = self
        menu.addItem(macroItem)

        menu.addItem(.separator())

        let websiteItem = NSMenuItem(
            title: "官网",
            action: #selector(openOfficialWebsiteMenuAction(_:)),
            keyEquivalent: ""
        )
        websiteItem.target = self
        menu.addItem(websiteItem)

        let aboutItem = NSMenuItem(
            title: "关于",
            action: #selector(showAboutMenuAction(_:)),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)

        return menu
    }

    override func showPreferences(_ sender: Any!) {
        SettingsWindowController.shared.show()
    }

    @objc private func openOfficialWebsiteMenuAction(_ sender: Any?) {
        if let url = URL(string: "https://ai.netkiller.cn") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func showMacroSettingsMenuAction(_ sender: Any?) {
        SettingsWindowController.shared.show(selectedTab: 4)
    }

    @objc private func showAboutMenuAction(_ sender: Any?) {
        SettingsWindowController.shared.show(selectedTab: 5)
    }

    @objc private func toggleInputModeMenuAction(_ sender: Any?) {
        let textClient = self.client() as? IMKTextInput
        toggleManualChineseEnglishMode(client: textClient)
    }

    @objc private func toggleAICompletionMenuAction(_ sender: Any?) {
        let settings = VolleySettings.shared
        let newValue = !settings.enableAICompletion
        settings.enableAICompletion = newValue
        if newValue {
            if let modelURL = settings.activeLLMModelURL {
                LocalLLMServerManager.shared.warmUp(modelURL: modelURL)
            } else {
                SettingsWindowController.shared.show(selectedTab: 3)
            }
        } else {
            dismissAICompletion()
            LocalLLMServerManager.shared.stop()
        }
    }

    // MARK: - Event Handling

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event, let textClient = sender as? IMKTextInput else {
            return false
        }

        if event.type == .flagsChanged {
            return handleFlagsChanged(event, client: textClient)
        }

        guard event.type == .keyDown else {
            return false
        }

        shiftPressedAlone = false
        rightControlPressedAlone = false

        let settings = VolleySettings.shared
        let keyboardManager = KeyboardDeviceManager.shared
        let connectedKeyboards = keyboardManager.connectedKeyboards
        let connectedIDs = Set(connectedKeyboards.map(\.id))

        // Resolve physical source keyboard (fallback to the sole connected keyboard if only one exists)
        var resolvedSource = keyboardManager.resolveKeyboardSource(
            forKeyCode: event.keyCode,
            isRepeat: event.isARepeat
        )
        if resolvedSource == nil, connectedKeyboards.count == 1, let sole = connectedKeyboards.first {
            resolvedSource = KeyboardDeviceManager.ResolvedKeyboardSource(
                deviceID: sole.id,
                vendorID: sole.vendorID,
                productID: sole.productID,
                hidUsage: HIDKeyMapping.hidUsage(forMacKeyCode: event.keyCode)
            )
        }

        let assignedRole: KeyboardInputRole? = resolvedSource.map { src in
            settings.keyboardRole(
                forDeviceID: src.deviceID,
                vendorID: src.vendorID,
                productID: src.productID,
                connectedIDs: connectedIDs
            )
        }

        // Macro keyboard handling runs BEFORE shortcut pass-through so modifier combos can trigger macros.
        // Skip macro execution while editing inside Volley's own Preferences window.
        if let src = resolvedSource,
           assignedRole == .macro,
           !SettingsWindowController.shared.isWindowKey {
            if let macro = settings.matchingMacro(
                forDeviceID: src.deviceID,
                vendorID: src.vendorID,
                productID: src.productID,
                connectedIDs: connectedIDs,
                keyCode: event.keyCode,
                hidUsage: src.hidUsage,
                modifiers: event.modifierFlags,
                activeAppBundleID: textClient.bundleIdentifier() ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            ) {
                lastActiveKeyboardDeviceID = src.deviceID
                lastActiveKeyboardRole = .macro
                if event.isARepeat {
                    return true
                }
                return executeKeyboardMacro(macro, client: textClient)
            }

            // Unmapped keys on a macro keyboard do not start Chinese composition
            clearChordTracking()
            dismissAICompletion()
            commitMarkedEnglishWordIfNeeded(client: textClient, recordForLearning: true)
            if let session {
                flushPendingLeadingSemicolon(session: session, client: textClient)
                if session.isComposing {
                    handlePendingCompositionOnSwitchToEnglish(session: session, client: textClient)
                }
            }
            lastActiveKeyboardDeviceID = src.deviceID
            lastActiveKeyboardRole = .macro
            return false
        }

        // Morse code keyboard: bound Morse keys are intercepted by CGEventTap; unmapped keys pass through cleanly
        if let src = resolvedSource, assignedRole == .morse {
            clearChordTracking()
            dismissAICompletion()
            dismissEnglishPredictions(clearBuffer: true)
            if let session {
                flushPendingLeadingSemicolon(session: session, client: textClient)
                if session.isComposing {
                    handlePendingCompositionOnSwitchToEnglish(session: session, client: textClient)
                }
            }
            lastActiveKeyboardDeviceID = src.deviceID
            lastActiveKeyboardRole = .morse
            return false
        }

        // Always pass through shortcuts with Command, Control, or Option
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !modifiers.intersection([.command, .control, .option]).isEmpty {
            clearChordTracking()
            dismissAICompletion()
            commitMarkedEnglishWordIfNeeded(client: textClient, recordForLearning: false)
            if let session {
                flushPendingLeadingSemicolon(session: session, client: textClient)
            }
            return false
        }

        let capsOn = event.modifierFlags.contains(.capsLock)
        lastCapsLockOn = capsOn

        // Keyboard explicitly assigned to English input
        if let src = resolvedSource, assignedRole == .english {
            let switchedFromOtherKeyboard = (lastActiveKeyboardDeviceID != nil && lastActiveKeyboardDeviceID != src.deviceID && lastActiveKeyboardRole != .english)
            lastActiveKeyboardDeviceID = src.deviceID
            lastActiveKeyboardRole = .english

            clearChordTracking()
            dismissAICompletion()
            if let session {
                flushPendingLeadingSemicolon(session: session, client: textClient)
                if session.isComposing {
                    handlePendingCompositionOnSwitchToEnglish(session: session, client: textClient)
                }
            }
            if switchedFromOtherKeyboard && settings.showModeHUD {
                ModeIndicatorHUD.shared.show(modeText: "英", near: currentCursorRect(for: textClient))
            }
            return handleEnglishModeKeyDown(event, capsOn: capsOn, client: textClient)
        }

        // Switching from an English/Macro keyboard back to a Chinese-assigned keyboard automatically returns to Chinese
        if let src = resolvedSource, assignedRole == .chinese {
            let switchedFromOtherKeyboard = (lastActiveKeyboardDeviceID != nil && lastActiveKeyboardDeviceID != src.deviceID)
            let previousRole = lastActiveKeyboardRole
            lastActiveKeyboardDeviceID = src.deviceID
            lastActiveKeyboardRole = .chinese

            if switchedFromOtherKeyboard && (previousRole == .english || previousRole == .macro) {
                Self.manualEnglishMode = false
                Self.manualEnglishUppercase = false
                commitMarkedEnglishWordIfNeeded(client: textClient, recordForLearning: true)
                if !capsOn && settings.showModeHUD {
                    ModeIndicatorHUD.shared.show(modeText: "中", near: currentCursorRect(for: textClient))
                }
            }
        }

        // Apple-style Caps Lock handling: when Caps Lock (.capsLock) is ON, type English directly.
        if capsOn {
            clearChordTracking()
            dismissAICompletion()
            if let session {
                flushPendingLeadingSemicolon(session: session, client: textClient)
                if session.isComposing {
                    handlePendingCompositionOnSwitchToEnglish(session: session, client: textClient)
                }
            }
            return handleEnglishModeKeyDown(event, capsOn: true, client: textClient)
        }

        if Self.manualEnglishMode {
            dismissAICompletion()
            return handleEnglishModeKeyDown(event, capsOn: false, client: textClient)
        }

        commitMarkedEnglishWordIfNeeded(client: textClient, recordForLearning: true)
        guard let session else {
            return false
        }
        syncSessionSettings(session)
        return handleChineseKeyDown(event, session: session, client: textClient)
    }

    private func commitActiveCompositionBeforeMacro(client: IMKTextInput) {
        clearChordTracking()
        dismissAICompletion()
        commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: true)

        if let session {
            flushPendingLeadingSemicolon(session: session, client: client)
            if session.isComposing {
                var committed = ""
                while session.isComposing {
                    let res = session.commitHighlightedCandidate()
                    committed += res.committedText
                    if !res.hasRemainingComposition {
                        break
                    }
                }
                if !committed.isEmpty {
                    insertCommittedText(committed, client: client)
                } else {
                    clearMarkedText(client: client)
                }
                CandidatePanelController.shared.hide()
            }
        }
    }

    private func executeKeyboardMacro(_ macro: KeyboardMacro, client: IMKTextInput) -> Bool {
        commitActiveCompositionBeforeMacro(client: client)
        switch macro.actionType {
        case .insertText:
            _ = MacroExecutionManager.shared.execute(macro: macro) { [weak self] text in
                self?.insertCommittedText(text, client: client)
                self?.completionContextBuffer.append(text)
            }
        case .functionKey, .runScript:
            _ = MacroExecutionManager.shared.execute(macro: macro)
        }
        return true
    }

    private func handleFlagsChanged(_ event: NSEvent, client: IMKTextInput) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Handle Caps Lock remapped to Right Control (keyCode 62) at the HID level.
        // Using a modifier key's .flagsChanged ensures Apple Terminal.app and all macOS apps
        // deliver the event cleanly to IMK without VT100 escape sequences, LED, or blue indicator.
        if event.keyCode == CapsLockHIDRemapper.remappedKeyCode,
           CapsLockHIDRemapper.shared.isRemapActive,
           VolleySettings.shared.capsLockBehavior != .systemDefault {
            shiftPressedAlone = false
            if flags == [.control] {
                rightControlPressedAlone = true
                rightControlPressTimestamp = event.timestamp
                return false
            }
            if flags.isEmpty && rightControlPressedAlone {
                rightControlPressedAlone = false
                if event.timestamp - rightControlPressTimestamp < 0.8 {
                    toggleModeFromInterceptedCapsLock(client: client)
                }
                return false
            }
            rightControlPressedAlone = false
            return false
        }

        rightControlPressedAlone = false

        if event.keyCode == 57 {
            shiftPressedAlone = false
            let capsOn = flags.contains(.capsLock)
            let now = DispatchTime.now().uptimeNanoseconds

            // Defense-in-depth fallback: if a native Caps Lock event reaches IMK when HID remapping
            // wasn't active yet, immediately clear hardware Caps Lock (LED OFF) and toggle Volley internally.
            if VolleySettings.shared.capsLockBehavior != .systemDefault {
                if capsOn {
                    lastCapsLockOn = false
                    suppressFallbackCapsOffUntilNs = now &+ 450_000_000
                    if MacroExecutionManager.setSystemCapsLockState(false) {
                        toggleModeFromInterceptedCapsLock(client: client)
                        return false
                    }
                } else if now <= suppressFallbackCapsOffUntilNs {
                    lastCapsLockOn = false
                    return false
                }
            }

            if capsOn != lastCapsLockOn {
                lastCapsLockOn = capsOn
                if capsOn {
                    clearChordTracking()
                    dismissAICompletion()
                    if let session {
                        flushPendingLeadingSemicolon(session: session, client: client)
                        if session.isComposing {
                            handlePendingCompositionOnSwitchToEnglish(session: session, client: client)
                        }
                    }
                    if VolleySettings.shared.showModeHUD {
                        let badge = (VolleySettings.shared.capsLockBehavior == .switchToLowercaseEnglish) ? "英" : "A"
                        ModeIndicatorHUD.shared.show(modeText: badge, near: currentCursorRect(for: client))
                    }
                } else {
                    Self.manualEnglishMode = false
                    Self.manualEnglishUppercase = false
                    commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: true)
                    if VolleySettings.shared.showModeHUD {
                        ModeIndicatorHUD.shared.show(modeText: "中", near: currentCursorRect(for: client))
                    }
                }
            }
            return false
        }

        guard VolleySettings.shared.enableShiftToggle else {
            shiftPressedAlone = false
            return false
        }

        let isShiftKey = (event.keyCode == 56 || event.keyCode == 60)
        if isShiftKey && flags == [.shift] {
            shiftPressedAlone = true
            shiftPressTimestamp = event.timestamp
            return false
        }

        if isShiftKey && flags.isEmpty && shiftPressedAlone {
            shiftPressedAlone = false
            if event.timestamp - shiftPressTimestamp < 0.6 {
                toggleManualChineseEnglishMode(client: client)
            }
            return false
        }

        shiftPressedAlone = false
        return false
    }

    private func handleEnglishModeKeyDown(_ event: NSEvent, capsOn: Bool, client: IMKTextInput) -> Bool {
        let settings = VolleySettings.shared
        let keyCode = event.keyCode
        let hasShift = event.modifierFlags.contains(.shift)
        let shouldOverrideToLower = capsOn && (settings.capsLockBehavior == .switchToLowercaseEnglish)
        let shouldOverrideToUpper = !capsOn && Self.manualEnglishMode && Self.manualEnglishUppercase
        let predictionActive = settings.enableEnglishPrediction && !IsSecureEventInputEnabled()

        // English prediction mode:
        // - When CGEventTap (Accessibility) is active: direct-commit without underline (global tap handles Tab/Esc/Arrows/Backspace).
        // - When CGEventTap is inactive: universal macOS NSTextInputClient markedText composition so Tab/Esc/Backspace/Arrows
        //   and exact caret positioning work reliably in EVERY macOS app (including Electron/Chromium/WebView) without Accessibility.
        let useMarkedEnglish = englishWordIsMarked || !MacroExecutionManager.shared.isEventTapActive

        if !predictionActive && (englishWordIsMarked || !englishWordBuffer.isEmpty || !activeEnglishPredictions.isEmpty) {
            commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: false)
        }

        let panelVisible = EnglishPredictionPanelController.shared.isVisible
        if englishWordIsMarked || !englishWordBuffer.isEmpty || !activeEnglishPredictions.isEmpty || panelVisible {
            let itemCount = activeEnglishItemCount()
            let cols = max(1, VolleySettings.shared.pageSize)
            let pageStep = cols * EnglishPredictionViewModel.expandedVisibleRows

            // IMK fallback for top-row 1..pageSize when CGEventTap is inactive
            if !hasShift,
               itemCount > 0,
               let digitIdx = Self.englishPredictionDigitIndex(forKeyCode: keyCode) {
                if isEnglishGridExpanded {
                    if digitIdx < cols {
                        let rowStart = (highlightedEnglishIndex / cols) * cols
                        let target = rowStart + digitIdx
                        if target < itemCount {
                            acceptActiveEnglishItem(at: target, client: client)
                            return true
                        }
                    }
                } else if digitIdx < itemCount {
                    acceptActiveEnglishItem(at: digitIdx, client: client)
                    return true
                }
            }

            switch keyCode {
            case 48: // Tab -> pass through in terminals (and optionally IDEs); commit elsewhere
                if TerminalAppDetector.shared.shouldPassThroughTab(
                    clientBundleID: client.bundleIdentifier(),
                    includeIDEs: VolleySettings.shared.passThroughTabInIDEs
                ) {
                    commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: true)
                    return false
                }
                if !hasShift && itemCount > 0 {
                    let idx = min(max(highlightedEnglishIndex, 0), itemCount - 1)
                    acceptActiveEnglishItem(at: idx, client: client)
                    return true
                }
                commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: true)
                return false

            case 53: // Esc -> keep typed letters, remove underline if marked, hide prediction bar
                if englishWordIsMarked || itemCount > 0 || panelVisible {
                    commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: false)
                    return true
                }
                dismissEnglishPredictions(clearBuffer: true)
                return false

            case 51: // Backspace
                if englishWordIsMarked {
                    if !englishWordBuffer.isEmpty {
                        englishWordBuffer.removeLast()
                    }
                    if englishWordBuffer.isEmpty {
                        dismissEnglishPredictions(clearBuffer: true)
                        clearMarkedText(client: client)
                    } else {
                        setMarkedText(englishWordBuffer, client: client)
                        refreshEnglishPredictions(client: client)
                    }
                    return true
                }
                if !MacroExecutionManager.shared.isEventTapActive {
                    if !englishWordBuffer.isEmpty {
                        englishWordBuffer.removeLast()
                    }
                    if englishWordBuffer.count >= 2 || (isEnglishGridExpanded && activeEnglishTab != .predictions) {
                        let expectedBuffer = englishWordBuffer
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in
                            guard let self,
                                  self.englishWordBuffer == expectedBuffer,
                                  let activeClient = self.client() else { return }
                            self.refreshEnglishPredictions(client: activeClient)
                        }
                    } else {
                        dismissEnglishPredictions(clearBuffer: englishWordBuffer.isEmpty)
                    }
                }
                return false

            case 125: // Down Arrow -> expand or move down 1 row (IMK fallback)
                if !hasShift && (itemCount > 0 || panelVisible) {
                    if isEnglishGridExpanded {
                        if itemCount > 0 {
                            highlightedEnglishIndex = min(itemCount - 1, highlightedEnglishIndex + cols)
                        }
                    } else {
                        isEnglishGridExpanded = true
                        activeEnglishTab = .predictions
                        refreshEnglishPredictionsForExpandedMode()
                        let expandedCount = activeEnglishItemCount()
                        if highlightedEnglishIndex < cols && expandedCount > cols {
                            highlightedEnglishIndex = min(expandedCount - 1, highlightedEnglishIndex + cols)
                        }
                    }
                    showEnglishPredictionPanel(client: client)
                    return true
                }
                commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: false)
                return false

            case 126: // Up Arrow -> move up 1 row / collapse (IMK fallback)
                if !hasShift && (itemCount > 0 || panelVisible) {
                    if isEnglishGridExpanded {
                        if highlightedEnglishIndex < cols {
                            isEnglishGridExpanded = false
                            activeEnglishTab = .predictions
                            highlightedEnglishIndex = min(highlightedEnglishIndex, max(0, min(activeEnglishPredictions.count, cols) - 1))
                        } else {
                            highlightedEnglishIndex = max(0, highlightedEnglishIndex - cols)
                        }
                    } else if itemCount > 0 {
                        highlightedEnglishIndex = (highlightedEnglishIndex - 1 + itemCount) % itemCount
                    }
                    showEnglishPredictionPanel(client: client)
                    return true
                }
                commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: false)
                return false

            case 123: // Left Arrow -> move left in expanded matrix (IMK fallback)
                if !hasShift && isEnglishGridExpanded && itemCount > 0 {
                    highlightedEnglishIndex = max(0, highlightedEnglishIndex - 1)
                    showEnglishPredictionPanel(client: client)
                    return true
                }
                commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: false)
                return false

            case 124: // Right Arrow -> move right in expanded matrix (IMK fallback)
                if !hasShift && isEnglishGridExpanded && itemCount > 0 {
                    highlightedEnglishIndex = min(itemCount - 1, highlightedEnglishIndex + 1)
                    showEnglishPredictionPanel(client: client)
                    return true
                }
                commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: false)
                return false

            case 27, 33: // `-` or `[` -> page up 5 rows when expanded (IMK fallback)
                if !hasShift && isEnglishGridExpanded && itemCount > 0 {
                    highlightedEnglishIndex = max(0, highlightedEnglishIndex - pageStep)
                    showEnglishPredictionPanel(client: client)
                    return true
                }
                break

            case 24, 30: // `=` or `]` -> page down 5 rows when expanded (IMK fallback)
                if !hasShift && isEnglishGridExpanded && itemCount > 0 {
                    highlightedEnglishIndex = min(itemCount - 1, highlightedEnglishIndex + pageStep)
                    showEnglishPredictionPanel(client: client)
                    return true
                }
                break

            case 36, 76: // Return / Keypad Enter -> commit when expanded, else commit marked word and pass Enter through
                if isEnglishGridExpanded && itemCount > 0 {
                    let idx = min(max(highlightedEnglishIndex, 0), itemCount - 1)
                    acceptActiveEnglishItem(at: idx, client: client)
                    return true
                }
                commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: true)
                return false

            case 49: // Space -> atomically commit marked word + space (or pass through in direct mode)
                if englishWordIsMarked {
                    recordCompletedEnglishWordIfEligible()
                    let committed = englishWordBuffer + " "
                    dismissEnglishPredictions(clearBuffer: true)
                    insertCommittedText(committed, client: client)
                    return true
                }
                recordCompletedEnglishWordIfEligible()
                dismissEnglishPredictions(clearBuffer: true)
                return false

            default:
                break
            }
        }

        // Check if this key produces a single ASCII letter
        if let chars = event.characters, chars.count == 1, let ch = chars.first, ch.isASCII, ch.isLetter {
            let outputChar: String
            if shouldOverrideToLower {
                outputChar = hasShift ? String(ch).uppercased() : String(ch).lowercased()
            } else if shouldOverrideToUpper {
                outputChar = hasShift ? String(ch).lowercased() : String(ch).uppercased()
            } else {
                outputChar = String(ch)
            }

            if predictionActive {
                if useMarkedEnglish {
                    if englishWordBuffer.count >= 40 {
                        let committed = englishWordBuffer + outputChar
                        dismissEnglishPredictions(clearBuffer: true)
                        insertCommittedText(committed, client: client)
                        return true
                    }
                    englishWordBuffer.append(outputChar)
                    englishWordIsMarked = true
                    setMarkedText(englishWordBuffer, client: client)
                    refreshEnglishPredictions(client: client)
                    return true
                }

                let beforeSel = client.selectedRange()
                syncEnglishWordBufferBeforeTyping(client: client, selectedRange: beforeSel, now: event.timestamp)

                // Direct-commit mode (when CGEventTap is active): insert immediately without underline
                insertCommittedText(outputChar, client: client)
                lastEnglishKeystrokeTime = event.timestamp
                let afterSel = client.selectedRange()
                if afterSel.location != NSNotFound {
                    lastEnglishCursorLocation = afterSel.location
                } else if beforeSel.location != NSNotFound {
                    lastEnglishCursorLocation = beforeSel.location + outputChar.utf16.count
                } else {
                    lastEnglishCursorLocation = nil
                }

                if englishWordBuffer.count >= 40 {
                    dismissEnglishPredictions(clearBuffer: true)
                    return true
                }
                englishWordBuffer.append(outputChar)
                refreshEnglishPredictions(client: client)
                return true
            }

            // Prediction OFF or password field: direct English typing
            if shouldOverrideToLower || shouldOverrideToUpper {
                insertCommittedText(outputChar, client: client)
                return true
            }
            return false
        }

        // Allow code/CLI joiners (`_`, `-`, `.`, `:`) to continue the English prediction buffer
        // ONLY when an enabled technical/developer lexicon actually matches the extended prefix
        // (e.g. `fmt.` -> `fmt.Println`, `std:` -> `std::vector`, `ssh-` -> `ssh-keygen`, `__` -> `__init__`).
        if predictionActive,
           let chars = event.characters, chars.count == 1, let ch = chars.first,
           (ch == "_" || ch == "-" || ch == "." || ch == ":"),
           (!englishWordBuffer.isEmpty || ch == "_"),
           englishWordBuffer.count < 40,
           let predictor = VolleyEngineProvider.shared.englishPredictor {
            if useMarkedEnglish {
                let candidate = englishWordBuffer + String(ch)
                if candidate == "_" || predictor.hasDomainPrefixMatch(for: candidate) {
                    englishWordBuffer = candidate
                    englishWordIsMarked = true
                    setMarkedText(englishWordBuffer, client: client)
                    refreshEnglishPredictions(client: client)
                    return true
                }
            } else {
                let beforeSel = client.selectedRange()
                syncEnglishWordBufferBeforeTyping(client: client, selectedRange: beforeSel, now: event.timestamp)
                let candidate = englishWordBuffer + String(ch)
                if candidate == "_" || predictor.hasDomainPrefixMatch(for: candidate) {
                    insertCommittedText(String(ch), client: client)
                    lastEnglishKeystrokeTime = event.timestamp
                    let afterSel = client.selectedRange()
                    if afterSel.location != NSNotFound {
                        lastEnglishCursorLocation = afterSel.location
                    } else if beforeSel.location != NSNotFound {
                        lastEnglishCursorLocation = beforeSel.location + 1
                    } else {
                        lastEnglishCursorLocation = nil
                    }
                    englishWordBuffer = candidate
                    refreshEnglishPredictions(client: client)
                    return true
                }
            }
        }

        // Non-letter key while tracking an English word
        if englishWordIsMarked {
            if isEnglishWordBoundaryKey(keyCode: keyCode, characters: event.characters) {
                recordCompletedEnglishWordIfEligible()
            }
            if let chars = event.characters,
               !chars.isEmpty,
               chars.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) {
                let committed = englishWordBuffer + chars
                dismissEnglishPredictions(clearBuffer: true)
                insertCommittedText(committed, client: client)
                return true
            }
            commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: false)
            return false
        }

        if !englishWordBuffer.isEmpty || !activeEnglishPredictions.isEmpty {
            if isEnglishWordBoundaryKey(keyCode: keyCode, characters: event.characters) {
                recordCompletedEnglishWordIfEligible()
            }
            dismissEnglishPredictions(clearBuffer: true)
        }

        return false
    }

    private func handlePendingCompositionOnSwitchToEnglish(session: InputSession, client: IMKTextInput) {
        guard session.isComposing else { return }
        switch VolleySettings.shared.switchToEnglishCommitBehavior {
        case .commitRawASCII:
            let result = session.commitRawBuffer()
            if !result.committedText.isEmpty {
                insertCommittedText(result.committedText, client: client)
            }
        case .commitHighlightedCandidate:
            let result = session.commitHighlightedCandidate()
            session.clear()
            if !result.committedText.isEmpty {
                insertCommittedText(result.committedText, client: client)
            }
        case .clearBuffer:
            session.clear()
            clearMarkedText(client: client)
        }
        CandidatePanelController.shared.hide()
    }

    private func toggleModeFromInterceptedCapsLock(client: IMKTextInput?) {
        shiftPressedAlone = false
        clearChordTracking()
        dismissAICompletion()
        commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: Self.manualEnglishMode)
        if !Self.manualEnglishMode, let session, let client {
            flushPendingLeadingSemicolon(session: session, client: client)
            if session.isComposing {
                handlePendingCompositionOnSwitchToEnglish(session: session, client: client)
            }
        }

        Self.manualEnglishMode.toggle()
        if Self.manualEnglishMode {
            Self.manualEnglishUppercase = (VolleySettings.shared.capsLockBehavior == .switchToUppercaseEnglish)
        } else {
            Self.manualEnglishUppercase = false
        }

        if VolleySettings.shared.showModeHUD {
            let modeBadge: String
            if !Self.manualEnglishMode {
                modeBadge = "中"
            } else {
                modeBadge = Self.manualEnglishUppercase ? "A" : "英"
            }
            let cursor = client.map { currentCursorRect(for: $0) } ?? .zero
            ModeIndicatorHUD.shared.show(modeText: modeBadge, near: cursor)
        }
    }

    private func toggleManualChineseEnglishMode(client: IMKTextInput?) {
        clearChordTracking()
        dismissAICompletion()
        commitMarkedEnglishWordIfNeeded(client: client, recordForLearning: Self.manualEnglishMode)
        if !Self.manualEnglishMode, let session, let client {
            flushPendingLeadingSemicolon(session: session, client: client)
            if session.isComposing {
                handlePendingCompositionOnSwitchToEnglish(session: session, client: client)
            }
        }

        Self.manualEnglishMode.toggle()
        Self.manualEnglishUppercase = false
        if VolleySettings.shared.showModeHUD {
            let modeBadge = Self.manualEnglishMode ? "英" : "中"
            let cursor = client.map { currentCursorRect(for: $0) } ?? .zero
            ModeIndicatorHUD.shared.show(modeText: modeBadge, near: cursor)
        }
    }

    private func handleChineseKeyDown(_ event: NSEvent, session: InputSession, client: IMKTextInput) -> Bool {
        let keyCode = event.keyCode
        let hasShift = event.modifierFlags.contains(.shift)
        let settings = VolleySettings.shared

        // In Quanpin (拼音) mode with Dvorak or Colemak-DH selected, remap physical ANSI keys
        var chars = event.characters ?? ""
        var rawChars = event.charactersIgnoringModifiers ?? ""
        if session.inputMode == .quanpin,
           settings.pinyinKeyboardLayout != .qwerty,
           !hasShift,
           let remapped = settings.pinyinKeyboardLayout.character(forKeyCode: keyCode) {
            chars = String(remapped)
            rawChars = String(remapped)
        }

        let singleLowerChar: Character? = (!hasShift && chars.count == 1) ? chars.first : nil

        // MARK: Resolve Pending Leading `;` (when `;` landed slightly before an `ing`-compatible initial)
        if hasPendingLeadingSemicolon {
            if keyCode == 51 || keyCode == 53 {
                clearPendingSemicolonState()
                if session.isComposing {
                    refreshCompositionUI(session: session, client: client)
                } else {
                    clearMarkedText(client: client)
                }
                return true
            }

            let dtMs = (event.timestamp - pendingSemicolonTimestamp) * 1000.0
            if session.inputMode == .shuangpin,
               settings.enableChordInput,
               settings.enableChordAutoReorder,
               let k2 = singleLowerChar,
               k2 >= "a" && k2 <= "z",
               dtMs <= Double(settings.chordWindowMs),
               !Shuangpin.decodeChord(";", k2, scheme: session.scheme, allowAutoReorder: true).isEmpty {
                clearPendingSemicolonState()
                let prioritizeByFreq = (dtMs <= Self.strictSimultaneousThresholdMs)
                session.appendChord(";", k2, prioritizeByFrequency: prioritizeByFreq)
                refreshCompositionUI(session: session, client: client)
                return true
            }

            // Not a valid `; + initial` chord -> commit the pending `；` first, then continue normally
            flushPendingLeadingSemicolon(session: session, client: client)
        }

        // MARK: Not Currently Composing
        if !session.isComposing {
            clearChordTracking()

            // Handle active AI completion suggestion before normal idle keys
            if let suggestion = activeCompletionText {
                if !hasShift && keyCode == settings.llmAcceptKey.keyCode {
                    if keyCode == 48 && TerminalAppDetector.shared.shouldPassThroughTab(
                        clientBundleID: client.bundleIdentifier(),
                        includeIDEs: VolleySettings.shared.passThroughTabInIDEs
                    ) {
                        dismissAICompletion()
                        return false
                    }
                    dismissAICompletion()
                    insertCommittedText(suggestion, client: client)
                    completionContextBuffer.append(suggestion)
                    return true
                }
                if keyCode == 53 { // Escape dismisses AI suggestion without side effects
                    dismissAICompletion()
                    return true
                }
            }
            // Any other key immediately cancels pending/visible AI suggestion
            dismissAICompletion()

            // Track Backspace / Return in fallback context buffer & undo accidental commits on Backspace
            if keyCode == 51 {
                completionContextBuffer.deleteLastCharacter()
                session.handleIdleBackspace()
                return false
            }
            session.clearLastCommitUndoState()
            if keyCode == 36 || keyCode == 76 {
                completionContextBuffer.clear()
                return false
            }

            // Leading `;` in Shuangpin schemes with `;` = `ing`: synchronously show marked `；` to allow `{;, j}` chord
            if session.inputMode == .shuangpin,
               settings.enableChordInput,
               settings.enableChordAutoReorder,
               session.scheme.usesSemicolonFinal,
               !hasShift,
               chars == ";" {
                beginPendingLeadingSemicolon(timestamp: event.timestamp, session: session, client: client)
                return true
            }

            // Lowercase a-z starts composition SYNCHRONOUSLY (immediately sets markedText -> zero browser duplication!)
            if let ch = singleLowerChar, ch >= "a" && ch <= "z" {
                session.appendKey(ch)
                if session.inputMode == .shuangpin && settings.enableChordInput && !event.isARepeat {
                    lastChordCandidateKey = ch
                    lastChordCandidateTimestamp = event.timestamp
                }
                refreshCompositionUI(session: session, client: client)
                return true
            }

            if !chars.isEmpty, let mapped = punctuationMapper.map(chars) {
                insertCommittedText(mapped, client: client)
                recordCommitAndMaybeScheduleAI(mapped, client: client, triggerAI: true)
                return true
            }

            return false
        }

        // MARK: Currently Composing
        if isCandidateGridExpanded, case .unicode(let category) = activeExpandedTab {
            let symbols = UnicodeSymbolCatalog.items(for: category)
            let cols = max(1, session.pageSize)
            let pageStep = cols * CandidateViewModel.expandedVisibleRows
            switch keyCode {
            case 53: // Escape -> cancel composition & close panel
                clearChordTracking()
                resetExpandedCandidateState()
                session.clear()
                clearMarkedText(client: client)
                CandidatePanelController.shared.hide()
                return true

            case 49, 36, 76: // Space / Return -> commit highlighted Unicode emoji/symbol
                if !symbols.isEmpty {
                    let idx = min(max(0, selectedSymbolIndex), symbols.count - 1)
                    commitUnicodeSymbol(symbols[idx], session: session, client: client)
                }
                return true

            case 123: // Left Arrow
                if selectedSymbolIndex > 0 {
                    selectedSymbolIndex -= 1
                    refreshCompositionUI(session: session, client: client)
                }
                return true

            case 124: // Right Arrow
                if selectedSymbolIndex + 1 < symbols.count {
                    selectedSymbolIndex += 1
                    refreshCompositionUI(session: session, client: client)
                }
                return true

            case 126: // Up Arrow
                selectedSymbolIndex = max(0, selectedSymbolIndex - cols)
                refreshCompositionUI(session: session, client: client)
                return true

            case 125: // Down Arrow
                if !symbols.isEmpty {
                    selectedSymbolIndex = min(symbols.count - 1, selectedSymbolIndex + cols)
                    refreshCompositionUI(session: session, client: client)
                }
                return true

            case 48: // Tab -> jump 5 rows
                if !symbols.isEmpty {
                    let delta = hasShift ? -pageStep : pageStep
                    selectedSymbolIndex = min(max(0, selectedSymbolIndex + delta), symbols.count - 1)
                    refreshCompositionUI(session: session, client: client)
                }
                return true

            default:
                if !hasShift, chars.count == 1, let ch = chars.first, ch >= "1" && ch <= "9" {
                    let digitIdx = Int(ch.asciiValue! - Character("1").asciiValue!)
                    if digitIdx < cols {
                        let rowStart = (selectedSymbolIndex / cols) * cols
                        let target = rowStart + digitIdx
                        if target < symbols.count {
                            commitUnicodeSymbol(symbols[target], session: session, client: client)
                        }
                    }
                    return true
                }
                if !hasShift && (rawChars == "-" || rawChars == "[") {
                    selectedSymbolIndex = max(0, selectedSymbolIndex - pageStep)
                    refreshCompositionUI(session: session, client: client)
                    return true
                }
                if !hasShift && (rawChars == "=" || rawChars == "]") {
                    if !symbols.isEmpty {
                        selectedSymbolIndex = min(symbols.count - 1, selectedSymbolIndex + pageStep)
                        refreshCompositionUI(session: session, client: client)
                    }
                    return true
                }
                // Typing Backspace or a-z exits Unicode tab back to normal composition editing
                resetExpandedCandidateState()
            }
        }

        switch keyCode {
        case 53: // Escape -> cancel composition
            clearChordTracking()
            resetExpandedCandidateState()
            session.clear()
            clearMarkedText(client: client)
            CandidatePanelController.shared.hide()
            return true

        case 51: // Backspace -> delete last raw key or last chorded syllable
            clearChordTracking()
            resetExpandedCandidateState()
            session.deleteBackward()
            refreshCompositionUI(session: session, client: client)
            return true

        case 36, 76: // Return / Keypad Enter -> commit raw ASCII letters
            clearChordTracking()
            resetExpandedCandidateState()
            let result = session.commitRawBuffer()
            insertCommittedText(result.committedText, client: client)
            CandidatePanelController.shared.hide()
            return true

        case 49: // Space -> commit highlighted candidate
            clearChordTracking()
            resetExpandedCandidateState()
            let result = session.commitHighlightedCandidate()
            applyCommitResult(result, session: session, client: client)
            return true

        case 123: // Left Arrow -> previous candidate
            clearChordTracking()
            session.moveSelectionLeft()
            refreshCompositionUI(session: session, client: client)
            return true

        case 124: // Right Arrow -> next candidate
            clearChordTracking()
            session.moveSelectionRight()
            refreshCompositionUI(session: session, client: client)
            return true

        case 126: // Up Arrow -> move up 1 row in 5×N matrix (or collapse from row 0), else previous page
            clearChordTracking()
            let cols = max(1, session.pageSize)
            if isCandidateGridExpanded {
                if session.selectedIndex < cols {
                    resetExpandedCandidateState()
                } else {
                    session.moveSelection(by: -cols)
                }
            } else {
                session.previousPage()
            }
            refreshCompositionUI(session: session, client: client)
            return true

        case 125: // Down Arrow -> expand downward into 5×N matrix (5 rows × pageSize cols), or move down 1 row
            clearChordTracking()
            let cols = max(1, session.pageSize)
            if isCandidateGridExpanded {
                session.moveSelection(by: cols)
            } else {
                isCandidateGridExpanded = true
                activeExpandedTab = .candidates
                if session.selectedIndex < cols && session.candidates.count > cols {
                    session.moveSelection(by: cols)
                }
            }
            refreshCompositionUI(session: session, client: client)
            return true

        case 48: // Tab -> jump page (5 rows × pageSize when expanded, else next/previous page)
            clearChordTracking()
            if isCandidateGridExpanded {
                let step = max(1, session.pageSize) * CandidateViewModel.expandedVisibleRows
                session.moveSelection(by: hasShift ? -step : step)
            } else if hasShift {
                session.previousPage()
            } else {
                session.nextPage()
            }
            refreshCompositionUI(session: session, client: client)
            return true

        default:
            break
        }

        // Page navigation keys: - / = or [ / ]
        if !hasShift {
            let expandedStep = max(1, session.pageSize) * CandidateViewModel.expandedVisibleRows
            if rawChars == "-" || rawChars == "[" {
                clearChordTracking()
                if isCandidateGridExpanded {
                    session.moveSelection(by: -expandedStep)
                } else {
                    session.previousPage()
                }
                refreshCompositionUI(session: session, client: client)
                return true
            }
            if rawChars == "=" || rawChars == "]" {
                clearChordTracking()
                if isCandidateGridExpanded {
                    session.moveSelection(by: expandedStep)
                } else {
                    session.nextPage()
                }
                refreshCompositionUI(session: session, client: client)
                return true
            }
        }

        // Number keys: 1..pageSize select in 1-row bar (and optionally within active row if pressed while expanded)
        if !hasShift, chars.count == 1, let ch = chars.first, ch >= "1" && ch <= "9" {
            clearChordTracking()
            let digitIdx = Int(ch.asciiValue! - Character("1").asciiValue!)
            let cols = max(1, session.pageSize)
            if isCandidateGridExpanded {
                if digitIdx < cols {
                    let rowStart = (session.selectedIndex / cols) * cols
                    if let result = session.commitCandidate(atIndex: rowStart + digitIdx) {
                        resetExpandedCandidateState()
                        applyCommitResult(result, session: session, client: client)
                        return true
                    }
                }
                return true
            }
            if digitIdx < session.pageSize, let result = session.commitCandidate(atPageIndex: digitIdx) {
                applyCommitResult(result, session: session, client: client)
                return true
            }
            return true
        }

        // Semicolon `;` while composing
        if !hasShift, chars == ";" {
            if session.inputMode == .shuangpin {
                // If we just typed a 1st key within chordWindowMs and it forms a valid `;` chord -> upgrade to chord!
                if settings.enableChordInput,
                   let first = lastChordCandidateKey,
                   !session.isAtSyllableBoundary {
                    let dtMs = (event.timestamp - lastChordCandidateTimestamp) * 1000.0
                    clearChordTracking()
                    if dtMs <= Double(settings.chordWindowMs),
                       !Shuangpin.decodeChord(first, ";", scheme: session.scheme, allowAutoReorder: settings.enableChordAutoReorder).isEmpty {
                        let prioritizeByFreq = (dtMs <= Self.strictSimultaneousThresholdMs)
                        session.upgradeLastKeyToChord(";", prioritizeByFrequency: prioritizeByFreq)
                        refreshCompositionUI(session: session, client: client)
                        return true
                    }
                }
                clearChordTracking()

                if Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: session.rawBuffer, scheme: session.scheme) {
                    session.appendKey(";")
                    refreshCompositionUI(session: session, client: client)
                    return true
                }

                // At an even syllable boundary with chord auto-reorder ON: allow `{;, j}` chord (e.g. `bz` + `{;, j}` -> 北京)
                if session.isAtSyllableBoundary,
                   settings.enableChordInput,
                   settings.enableChordAutoReorder,
                   session.scheme.usesSemicolonFinal {
                    beginPendingLeadingSemicolon(timestamp: event.timestamp, session: session, client: client)
                    return true
                }
            }
            clearChordTracking()
            commitAllAndAppend(punctuation: "；", session: session, client: client)
            return true
        }

        // In Quanpin mode, apostrophe `'` acts as an explicit syllable separator (e.g. xi'an -> 西安)
        if session.inputMode == .quanpin, !hasShift, chars == "'" {
            clearChordTracking()
            session.appendKey("'")
            refreshCompositionUI(session: session, client: client)
            return true
        }

        // Lowercase a-z extends composing buffer (with synchronous chord upgrade in Shuangpin mode!)
        if let ch = singleLowerChar, ch >= "a" && ch <= "z" {
            resetExpandedCandidateState()
            if session.inputMode == .shuangpin && settings.enableChordInput {
                if !session.isAtSyllableBoundary, let first = lastChordCandidateKey {
                    let dtMs = (event.timestamp - lastChordCandidateTimestamp) * 1000.0
                    clearChordTracking()
                    if ch != first && dtMs <= Double(settings.chordWindowMs) {
                        // Synchronous chord upgrade! (e.g. `s` + `v` within 55ms -> chord `{s, v}` -> `zhong`!)
                        let prioritizeByFreq = (dtMs <= Self.strictSimultaneousThresholdMs)
                        session.upgradeLastKeyToChord(ch, prioritizeByFrequency: prioritizeByFreq)
                        refreshCompositionUI(session: session, client: client)
                        return true
                    }
                    // Otherwise normal sequential 2nd key
                    session.appendKey(ch)
                    refreshCompositionUI(session: session, client: client)
                    return true
                } else if session.isAtSyllableBoundary {
                    // Start of a new syllable: append synchronously and remember timestamp for potential chord!
                    session.appendKey(ch)
                    if !event.isARepeat {
                        lastChordCandidateKey = ch
                        lastChordCandidateTimestamp = event.timestamp
                    }
                    refreshCompositionUI(session: session, client: client)
                    return true
                }
            }

            clearChordTracking()
            session.appendKey(ch)
            refreshCompositionUI(session: session, client: client)
            return true
        }

        // Punctuation while composing -> commit top candidate(s) + Chinese punctuation
        clearChordTracking()
        if !chars.isEmpty, let mapped = punctuationMapper.map(chars) {
            commitAllAndAppend(punctuation: mapped, session: session, client: client)
            return true
        }

        // Shift + letter while composing -> commit current candidates + uppercase letter
        if hasShift, chars.count == 1, let ch = chars.first, ch.isLetter {
            commitAllAndAppend(punctuation: String(ch), session: session, client: client)
            return true
        }

        return true
    }

    // MARK: - Composition & UI Updates

    private func applyCommitResult(_ result: CommitResult, session: InputSession, client: IMKTextInput) {
        if !result.committedText.isEmpty {
            insertCommittedText(result.committedText, client: client)
        }
        if result.hasRemainingComposition {
            refreshCompositionUI(session: session, client: client)
        } else {
            CandidatePanelController.shared.hide()
            if !result.committedText.isEmpty {
                recordCommitAndMaybeScheduleAI(result.committedText, client: client, triggerAI: true)
            }
        }
    }

    private func commitAllAndAppend(punctuation: String, session: InputSession, client: IMKTextInput) {
        var committed = ""
        while session.isComposing {
            let res = session.commitHighlightedCandidate()
            committed += res.committedText
            if !res.hasRemainingComposition {
                break
            }
        }
        committed += punctuation
        insertCommittedText(committed, client: client)
        CandidatePanelController.shared.hide()
        recordCommitAndMaybeScheduleAI(committed, client: client, triggerAI: true)
    }

    private func refreshCompositionUI(session: InputSession, client: IMKTextInput) {
        dismissAICompletion()
        guard session.isComposing else {
            resetExpandedCandidateState()
            clearMarkedText(client: client)
            CandidatePanelController.shared.hide()
            return
        }

        let preedit = session.preeditText
        setMarkedText(preedit, client: client)

        let activeSymbols: [String]
        if isCandidateGridExpanded, case .unicode(let category) = activeExpandedTab {
            activeSymbols = UnicodeSymbolCatalog.items(for: category)
        } else {
            activeSymbols = []
        }

        let cursorRect = currentCursorRect(for: client, isComposingMarkedText: true)
        CandidatePanelController.shared.update(
            allCandidates: session.candidates,
            pageCandidates: session.pageCandidates,
            pageSize: session.pageSize,
            selectedIndex: session.selectedIndex,
            highlightedIndexInPage: session.highlightedIndexInPage,
            isExpanded: isCandidateGridExpanded,
            activeTab: activeExpandedTab,
            unicodeSymbols: activeSymbols,
            selectedSymbolIndex: selectedSymbolIndex,
            cursorRect: cursorRect,
            onSelectIndexInPage: { [weak self] pageIdx in
                guard let self,
                      let session = self.session,
                      let activeClient = self.client() as? IMKTextInput,
                      let result = session.commitCandidate(atPageIndex: pageIdx) else {
                    return
                }
                self.clearChordTracking()
                self.resetExpandedCandidateState()
                self.applyCommitResult(result, session: session, client: activeClient)
            },
            onSelectAbsoluteIndex: { [weak self] absIdx in
                guard let self,
                      let session = self.session,
                      let activeClient = self.client() as? IMKTextInput,
                      let result = session.commitCandidate(atIndex: absIdx) else {
                    return
                }
                self.clearChordTracking()
                self.resetExpandedCandidateState()
                self.applyCommitResult(result, session: session, client: activeClient)
            },
            onHoverIndex: { [weak self] absIdx in
                guard let self else { return }
                if case .unicode = self.activeExpandedTab {
                    self.selectedSymbolIndex = absIdx
                    CandidatePanelController.shared.updateHoveredSelection(index: absIdx, isUnicode: true)
                } else if let session = self.session {
                    session.select(index: absIdx)
                    CandidatePanelController.shared.updateHoveredSelection(index: absIdx, isUnicode: false)
                }
            },
            onSelectTab: { [weak self] newTab in
                guard let self,
                      let session = self.session,
                      let activeClient = self.client() as? IMKTextInput else {
                    return
                }
                self.isCandidateGridExpanded = true
                self.activeExpandedTab = newTab
                self.selectedSymbolIndex = 0
                self.refreshCompositionUI(session: session, client: activeClient)
            },
            onSelectUnicodeSymbol: { [weak self] symbol in
                guard let self,
                      let session = self.session,
                      let activeClient = self.client() as? IMKTextInput else {
                    return
                }
                self.commitUnicodeSymbol(symbol, session: session, client: activeClient)
            },
            onToggleExpanded: { [weak self] in
                guard let self,
                      let session = self.session,
                      let activeClient = self.client() as? IMKTextInput else {
                    return
                }
                if self.isCandidateGridExpanded {
                    self.resetExpandedCandidateState()
                } else {
                    self.isCandidateGridExpanded = true
                    self.activeExpandedTab = .candidates
                    self.selectedSymbolIndex = 0
                }
                self.refreshCompositionUI(session: session, client: activeClient)
            }
        )
    }

    private func setMarkedText(_ text: String, client: IMKTextInput) {
        let utf16Len = (text as NSString).length
        let fullRange = NSRange(location: 0, length: utf16Len)
        let attributes = (mark(forStyle: Int(kTSMHiliteSelectedRawText), at: fullRange) as? [NSAttributedString.Key: Any])
            ?? [.underlineStyle: NSUnderlineStyle.single.rawValue]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        client.setMarkedText(
            attributed,
            selectionRange: NSRange(location: utf16Len, length: 0),
            replacementRange: Self.notFoundRange
        )
    }

    private func clearMarkedText(client: IMKTextInput) {
        client.setMarkedText(
            "",
            selectionRange: NSRange(location: 0, length: 0),
            replacementRange: Self.notFoundRange
        )
    }

    private func insertCommittedText(_ text: String, client: IMKTextInput) {
        client.insertText(text, replacementRange: Self.notFoundRange)
    }

    /// Synchronizes `englishWordBuffer` against the actual client caret/text before appending a new keystroke.
    /// Prevents stale buffer corruption when Electron/Chromium/Java apps consume Backspace, Return, Arrow,
    /// Cmd+A+Delete, or mouse-click focus changes without forwarding them to IMK.
    private func syncEnglishWordBufferBeforeTyping(
        client: IMKTextInput,
        selectedRange sel: NSRange,
        now: TimeInterval
    ) {
        let elapsed = (lastEnglishKeystrokeTime > 0 && now >= lastEnglishKeystrokeTime)
            ? (now - lastEnglishKeystrokeTime)
            : .infinity

        if sel.location != NSNotFound {
            // Typing over a non-empty selection always starts a fresh word
            if sel.length > 0 {
                englishWordBuffer.removeAll(keepingCapacity: true)
                lastEnglishCursorLocation = nil
                return
            }
            // Cursor at offset 0 (e.g. after sending chat message, Cmd+A+Delete, or new box)
            if sel.location == 0 {
                if !englishWordBuffer.isEmpty && (elapsed >= 0.35 || englishWordBuffer.count >= 2) {
                    englishWordBuffer.removeAll(keepingCapacity: true)
                    lastEnglishCursorLocation = nil
                }
                return
            }

            // During rapid mid-word typing (< 350ms) in Electron/Chromium, attributedSubstring can lag
            // 1 keystroke behind XPC insertText; keep our local buffer intact unless cursor clearly jumped.
            let isRapidTyping = !englishWordBuffer.isEmpty && elapsed < 0.35
            if isRapidTyping {
                if let expected = lastEnglishCursorLocation, sel.location != expected {
                    // Allow 1-char lag (sel.location == expected - 1) in async Electron renderers;
                    // treat larger backward/forward jumps as real cursor movement.
                    if sel.location < expected - 1 || sel.location > expected {
                        if let token = extractTrailingEnglishTokenBeforeCursor(client: client, selectedRange: sel) {
                            englishWordBuffer = token
                        } else {
                            englishWordBuffer.removeAll(keepingCapacity: true)
                        }
                    }
                }
                return
            }

            // Settled state (>= 350ms pause, or starting from empty buffer): trust actual text before cursor
            if let token = extractTrailingEnglishTokenBeforeCursor(client: client, selectedRange: sel) {
                englishWordBuffer = token
                return
            }

            // Client doesn't implement attributedSubstring: fall back to cursor-offset delta & timeout
            if let expected = lastEnglishCursorLocation, sel.location != expected {
                if sel.location < expected {
                    let deleted = expected - sel.location
                    if deleted <= englishWordBuffer.count {
                        englishWordBuffer.removeLast(deleted)
                    } else {
                        englishWordBuffer.removeAll(keepingCapacity: true)
                    }
                } else {
                    englishWordBuffer.removeAll(keepingCapacity: true)
                }
            } else if !englishWordBuffer.isEmpty && elapsed > 2.0 {
                englishWordBuffer.removeAll(keepingCapacity: true)
            }
            return
        }

        // Client does not expose selectedRange(): clear stale buffer after a pause
        if !englishWordBuffer.isEmpty {
            if elapsed > 1.8 || (activeEnglishPredictions.isEmpty && elapsed > 0.8) {
                englishWordBuffer.removeAll(keepingCapacity: true)
            }
        }
    }

    private func extractTrailingEnglishTokenBeforeCursor(
        client: IMKTextInput,
        selectedRange existingSel: NSRange? = nil
    ) -> String? {
        let sel = existingSel ?? client.selectedRange()
        guard sel.location != NSNotFound else { return nil }
        if sel.location == 0 { return "" }

        let lookback = min(sel.location, 40)
        let range = NSRange(location: sel.location - lookback, length: lookback)
        guard let text = client.attributedSubstring(from: range)?.string else {
            return nil
        }

        var reversedChars: [Character] = []
        for ch in text.reversed() {
            if (ch.isASCII && (ch.isLetter || ch.isNumber))
                || ch == "_" || ch == "-" || ch == "." || ch == ":" {
                reversedChars.append(ch)
            } else {
                break
            }
        }
        return String(reversedChars.reversed())
    }

    private func currentCursorRect(for client: IMKTextInput, isComposingMarkedText: Bool = false) -> NSRect {
        var lineRect = NSRect.zero
        if !isComposingMarkedText {
            let selected = client.selectedRange()
            if selected.location != NSNotFound {
                _ = client.attributes(forCharacterIndex: selected.location, lineHeightRectangle: &lineRect)
                if Self.isUsableCursorRect(lineRect) {
                    return lineRect
                }
                if selected.location > 0 {
                    lineRect = .zero
                    _ = client.attributes(forCharacterIndex: selected.location - 1, lineHeightRectangle: &lineRect)
                    if Self.isUsableCursorRect(lineRect) {
                        return lineRect
                    }
                }
            }
        }
        lineRect = .zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &lineRect)
        return Self.isUsableCursorRect(lineRect) ? lineRect : .zero
    }

    private static func isUsableCursorRect(_ rect: NSRect) -> Bool {
        guard rect.origin != .zero || rect.size != .zero else { return false }
        guard rect.origin.x.isFinite && rect.origin.y.isFinite
                && rect.size.width.isFinite && rect.size.height.isFinite else {
            return false
        }
        let expanded = rect.insetBy(dx: -40, dy: -40)
        return NSScreen.screens.contains { $0.frame.intersects(expanded) }
    }
}
