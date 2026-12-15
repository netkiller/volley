//
//  VolleyInputController.swift
//  volley
//
//  InputMethodKit controller for Volley 速录.
//  Supports simultaneous chorded Shuangpin (并击双拼), all 8 mainstream layouts,
//  dynamic user frequency memory, Apple-style Caps Lock switching, and Preferences UI.
//

import AppKit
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
            enableChordAutoReorder: settings.enableChordAutoReorder
        )
    }()

    private let punctuationMapper = PunctuationMapper()

    // Manual English override (via menu or optional Shift tap) when Caps Lock is OFF
    private static var manualEnglishMode: Bool = false

    // Tracks last observed Caps Lock (.capsLock) state
    private var lastCapsLockOn: Bool = false

    // Optional Shift-tap detection state
    private var shiftPressedAlone: Bool = false
    private var shiftPressTimestamp: TimeInterval = 0

    // Chord (并击) time-window buffering state
    private var pendingChordKey: Character? = nil
    private var pendingChordTimestamp: TimeInterval = 0
    private var pendingChordTimer: DispatchWorkItem? = nil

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
        session.enableChordAutoReorder = settings.enableChordAutoReorder
    }

    // MARK: - Chord Buffer Management

    private func isChordEligibleKey(_ ch: Character, scheme: ShuangpinScheme) -> Bool {
        if ch >= "a" && ch <= "z" {
            return true
        }
        if ch == ";" && scheme.usesSemicolonFinal {
            return true
        }
        return false
    }

    private func cancelPendingChordTimer() {
        pendingChordTimer?.cancel()
        pendingChordTimer = nil
    }

    private func clearPendingChord() {
        cancelPendingChordTimer()
        pendingChordKey = nil
        pendingChordTimestamp = 0
    }

    /// Flushes a buffered single key (either as Chinese semicolon `；` or as the 1st sequential Shuangpin key).
    private func flushPendingChordKey(session: InputSession, client: IMKTextInput) {
        guard let key = pendingChordKey else { return }
        clearPendingChord()

        if key == ";" {
            if session.isComposing {
                commitAllAndAppend(punctuation: "；", session: session, client: client)
            } else {
                insertCommittedText("；", client: client)
            }
        } else {
            session.appendKey(key)
            refreshCompositionUI(session: session, client: client)
        }
    }

    private func beginPendingChordKey(
        _ key: Character,
        timestamp: TimeInterval,
        session: InputSession,
        client: IMKTextInput
    ) {
        cancelPendingChordTimer()
        pendingChordKey = key
        pendingChordTimestamp = timestamp

        let windowSec = Double(VolleySettings.shared.chordWindowMs) / 1000.0
        let work = DispatchWorkItem { [weak self] in
            guard let self,
                  self.pendingChordKey != nil,
                  let activeSession = self.session,
                  let activeClient = self.client() as? IMKTextInput else {
                self?.clearPendingChord()
                return
            }
            self.flushPendingChordKey(session: activeSession, client: activeClient)
        }
        pendingChordTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + windowSec, execute: work)
    }

    // MARK: - IMKInputController Lifecycle

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        shiftPressedAlone = false
        clearPendingChord()
        lastCapsLockOn = NSEvent.modifierFlags.contains(.capsLock)
        CandidatePanelController.shared.hide()
    }

    override func deactivateServer(_ sender: Any!) {
        if let session, let textClient = sender as? IMKTextInput {
            flushPendingChordKey(session: session, client: textClient)
            if session.isComposing {
                let result = session.commitHighlightedCandidate()
                if !result.committedText.isEmpty {
                    insertCommittedText(result.committedText, client: textClient)
                }
                clearMarkedText(client: textClient)
            }
        } else {
            clearPendingChord()
            session?.clear()
        }
        shiftPressedAlone = false
        CandidatePanelController.shared.hide()
        super.deactivateServer(sender)
    }

    override func commitComposition(_ sender: Any!) {
        let textClient = (sender as? IMKTextInput) ?? (self.client() as? IMKTextInput)
        if let session, let textClient {
            flushPendingChordKey(session: session, client: textClient)
        } else {
            clearPendingChord()
        }

        guard let session, session.isComposing else {
            CandidatePanelController.shared.hide()
            return
        }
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

        let settingsItem = NSMenuItem(
            title: "偏好设置",
            action: #selector(showPreferences(_:)),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let inEnglish = isCurrentlyInEnglishMode()
        let modeTitle = inEnglish ? "切换到中文模式（Volley 速录）" : "切换到英文模式"
        let modeItem = NSMenuItem(
            title: modeTitle,
            action: #selector(toggleInputModeMenuAction(_:)),
            keyEquivalent: ""
        )
        modeItem.target = self
        menu.addItem(modeItem)

        return menu
    }

    override func showPreferences(_ sender: Any!) {
        SettingsWindowController.shared.show()
    }

    @objc private func toggleInputModeMenuAction(_ sender: Any?) {
        let textClient = self.client() as? IMKTextInput
        toggleManualChineseEnglishMode(client: textClient)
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

        // Pass through shortcuts with Command, Control, or Option (flushing pending chord key first)
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if !modifiers.intersection([.command, .control, .option]).isEmpty {
            if let session {
                flushPendingChordKey(session: session, client: textClient)
            }
            return false
        }

        // Apple-style Caps Lock handling: when Caps Lock (.capsLock) is ON, type English directly.
        let capsOn = event.modifierFlags.contains(.capsLock)
        lastCapsLockOn = capsOn
        if capsOn {
            if let session {
                flushPendingChordKey(session: session, client: textClient)
                if session.isComposing {
                    handlePendingCompositionOnSwitchToEnglish(session: session, client: textClient)
                }
            }
            return handleCapsLockEnglishKeyDown(event, client: textClient)
        }

        if Self.manualEnglishMode {
            return false
        }

        guard let session else {
            return false
        }
        syncSessionSettings(session)
        return handleChineseKeyDown(event, session: session, client: textClient)
    }

    private func handleFlagsChanged(_ event: NSEvent, client: IMKTextInput) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 57 {
            shiftPressedAlone = false
            let capsOn = flags.contains(.capsLock)
            if capsOn != lastCapsLockOn {
                lastCapsLockOn = capsOn
                if capsOn {
                    if let session {
                        flushPendingChordKey(session: session, client: client)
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

    private func handleCapsLockEnglishKeyDown(_ event: NSEvent, client: IMKTextInput) -> Bool {
        let behavior = VolleySettings.shared.capsLockBehavior
        guard behavior == .switchToLowercaseEnglish else {
            return false
        }

        guard let chars = event.characters, chars.count == 1, let ch = chars.first, ch.isASCII, ch.isLetter else {
            return false
        }
        let hasShift = event.modifierFlags.contains(.shift)
        let output = hasShift ? String(ch).uppercased() : String(ch).lowercased()
        insertCommittedText(output, client: client)
        return true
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

    private func toggleManualChineseEnglishMode(client: IMKTextInput?) {
        if !Self.manualEnglishMode, let session, let client {
            flushPendingChordKey(session: session, client: client)
            if session.isComposing {
                handlePendingCompositionOnSwitchToEnglish(session: session, client: client)
            }
        }

        Self.manualEnglishMode.toggle()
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

        // MARK: Chord (并击) Interception Layer (Shuangpin mode only)
        if session.inputMode == .shuangpin, settings.enableChordInput {
            let singleLowerChar: Character? = (!hasShift && chars.count == 1) ? chars.first : nil

            if let pending = pendingChordKey {
                // Ignore auto-repeat of the key currently waiting in chord buffer
                if event.isARepeat, singleLowerChar == pending {
                    return true
                }

                // Backspace / Escape while a single chord key is pending cancels it cleanly
                if keyCode == 51 || keyCode == 53 {
                    clearPendingChord()
                    if keyCode == 53, session.isComposing {
                        session.clear()
                        clearMarkedText(client: client)
                        CandidatePanelController.shared.hide()
                    }
                    return true
                }

                // Second chord-eligible key arrived -> check if it completes a simultaneous chord!
                if let k2 = singleLowerChar, isChordEligibleKey(k2, scheme: session.scheme) {
                    let dtMs = (event.timestamp - pendingChordTimestamp) * 1000.0
                    clearPendingChord()

                    if k2 != pending && dtMs <= Double(settings.chordWindowMs) {
                        // Guard against `;` followed quickly by an incompatible key (e.g. `；` then `g`)
                        if pending == ";" || k2 == ";" {
                            let validChord = !Shuangpin.decodeChord(
                                pending,
                                k2,
                                scheme: session.scheme,
                                allowAutoReorder: settings.enableChordAutoReorder
                            ).isEmpty
                            if !validChord {
                                if pending == ";" {
                                    // Flush `;` as Chinese semicolon, then start new chord with k2
                                    if session.isComposing {
                                        commitAllAndAppend(punctuation: "；", session: session, client: client)
                                    } else {
                                        insertCommittedText("；", client: client)
                                    }
                                    beginPendingChordKey(k2, timestamp: event.timestamp, session: session, client: client)
                                    return true
                                } else {
                                    // `pending` is a letter that cannot combine with `;`: append letter, then commit + `；`
                                    session.appendKey(pending)
                                    commitAllAndAppend(punctuation: "；", session: session, client: client)
                                    return true
                                }
                            }
                        }

                        // Valid simultaneous 2-key chord!
                        let prioritizeByFreq = (dtMs <= Self.strictSimultaneousThresholdMs)
                        session.appendChord(pending, k2, prioritizeByFrequency: prioritizeByFreq)
                        refreshCompositionUI(session: session, client: client)
                        return true
                    } else {
                        // Same key twice (e.g. `xx` -> xie) or exceeded chord window -> sequential handling
                        if pending == ";" {
                            if session.isComposing {
                                commitAllAndAppend(punctuation: "；", session: session, client: client)
                            } else {
                                insertCommittedText("；", client: client)
                            }
                            if k2 == ";" {
                                insertCommittedText("；", client: client)
                            } else {
                                beginPendingChordKey(k2, timestamp: event.timestamp, session: session, client: client)
                            }
                            return true
                        } else {
                            session.appendKey(pending)
                            if k2 == ";" {
                                if Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: session.rawBuffer, scheme: session.scheme) {
                                    session.appendKey(";")
                                    refreshCompositionUI(session: session, client: client)
                                } else {
                                    commitAllAndAppend(punctuation: "；", session: session, client: client)
                                }
                            } else {
                                session.appendKey(k2)
                                refreshCompositionUI(session: session, client: client)
                            }
                            return true
                        }
                    }
                }

                // Any non-chord key (Space, Enter, 1-9, punctuation, arrows) -> flush pending key first!
                flushPendingChordKey(session: session, client: client)
            } else if session.isAtSyllableBoundary,
                      !event.isARepeat,
                      let k1 = singleLowerChar,
                      isChordEligibleKey(k1, scheme: session.scheme) {
                // Start of a new syllable: buffer k1 briefly to catch simultaneous 2nd key (并击)
                beginPendingChordKey(k1, timestamp: event.timestamp, session: session, client: client)
                return true
            }
        }

        // MARK: Not Currently Composing
        if !session.isComposing {
            if !hasShift, chars.count == 1, let ch = chars.first, ch >= "a" && ch <= "z" {
                session.appendKey(ch)
                refreshCompositionUI(session: session, client: client)
                return true
            }

            if !chars.isEmpty, let mapped = punctuationMapper.map(chars) {
                insertCommittedText(mapped, client: client)
                return true
            }

            return false
        }

        // MARK: Currently Composing
        switch keyCode {
        case 53: // Escape -> cancel composition
            session.clear()
            clearMarkedText(client: client)
            CandidatePanelController.shared.hide()
            return true

        case 51: // Backspace -> delete last raw key or last chorded syllable
            session.deleteBackward()
            refreshCompositionUI(session: session, client: client)
            return true

        case 36, 76: // Return / Keypad Enter -> commit raw ASCII letters
            let result = session.commitRawBuffer()
            insertCommittedText(result.committedText, client: client)
            CandidatePanelController.shared.hide()
            return true

        case 49: // Space -> commit highlighted candidate
            let result = session.commitHighlightedCandidate()
            applyCommitResult(result, session: session, client: client)
            return true

        case 123: // Left Arrow -> previous candidate
            session.moveSelectionLeft()
            refreshCompositionUI(session: session, client: client)
            return true

        case 124: // Right Arrow -> next candidate
            session.moveSelectionRight()
            refreshCompositionUI(session: session, client: client)
            return true

        case 126: // Up Arrow -> previous page
            session.previousPage()
            refreshCompositionUI(session: session, client: client)
            return true

        case 125: // Down Arrow -> next page
            session.nextPage()
            refreshCompositionUI(session: session, client: client)
            return true

        case 48: // Tab -> next/previous page
            if hasShift {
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
            if rawChars == "-" || rawChars == "[" {
                session.previousPage()
                refreshCompositionUI(session: session, client: client)
                return true
            }
            if rawChars == "=" || rawChars == "]" {
                session.nextPage()
                refreshCompositionUI(session: session, client: client)
                return true
            }
        }

        // Number keys 1..9 select candidate on current page
        if !hasShift, chars.count == 1, let ch = chars.first, ch >= "1" && ch <= "9" {
            let pageIdx = Int(ch.asciiValue! - Character("1").asciiValue!)
            if pageIdx < session.pageSize, let result = session.commitCandidate(atPageIndex: pageIdx) {
                applyCommitResult(result, session: session, client: client)
                return true
            }
            return true
        }

        // Semicolon `;`: contextual `ing` final in Shuangpin schemes that use `;`, else commit + `；`
        if !hasShift, chars == ";" {
            if session.inputMode == .shuangpin,
               Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: session.rawBuffer, scheme: session.scheme) {
                session.appendKey(";")
                refreshCompositionUI(session: session, client: client)
                return true
            } else {
                commitAllAndAppend(punctuation: "；", session: session, client: client)
                return true
            }
        }

        // In Quanpin mode, apostrophe `'` acts as an explicit syllable separator (e.g. xi'an -> 西安)
        if session.inputMode == .quanpin, !hasShift, chars == "'" {
            session.appendKey("'")
            refreshCompositionUI(session: session, client: client)
            return true
        }

        // Lowercase a-z extends Shuangpin buffer
        if !hasShift, chars.count == 1, let ch = chars.first, ch >= "a" && ch <= "z" {
            session.appendKey(ch)
            refreshCompositionUI(session: session, client: client)
            return true
        }

        // Punctuation while composing -> commit top candidate(s) + Chinese punctuation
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
    }

    private func refreshCompositionUI(session: InputSession, client: IMKTextInput) {
        guard session.isComposing else {
            clearMarkedText(client: client)
            CandidatePanelController.shared.hide()
            return
        }

        let preedit = session.preeditText
        setMarkedText(preedit, client: client)

        let cursorRect = currentCursorRect(for: client)
        CandidatePanelController.shared.update(
            preedit: preedit,
            pageCandidates: session.pageCandidates,
            highlightedIndexInPage: session.highlightedIndexInPage,
            currentPage: session.currentPage,
            totalPages: session.totalPages,
            cursorRect: cursorRect,
            onSelectIndexInPage: { [weak self] pageIdx in
                guard let self,
                      let session = self.session,
                      let activeClient = self.client() as? IMKTextInput,
                      let result = session.commitCandidate(atPageIndex: pageIdx) else {
                    return
                }
                self.applyCommitResult(result, session: session, client: activeClient)
            },
            onPreviousPage: { [weak self] in
                guard let self,
                      let session = self.session,
                      let activeClient = self.client() as? IMKTextInput else {
                    return
                }
                session.previousPage()
                self.refreshCompositionUI(session: session, client: activeClient)
            },
            onNextPage: { [weak self] in
                guard let self,
                      let session = self.session,
                      let activeClient = self.client() as? IMKTextInput else {
                    return
                }
                session.nextPage()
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

    private func currentCursorRect(for client: IMKTextInput) -> NSRect {
        var lineRect = NSRect.zero
        _ = client.attributes(forCharacterIndex: 0, lineHeightRectangle: &lineRect)
        return lineRect
    }
}
