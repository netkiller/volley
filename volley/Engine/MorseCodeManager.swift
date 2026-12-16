//
//  MorseCodeManager.swift
//  volley
//
//  International Morse Code (ITU-R M.1677-1) decoder + real-time CW keyer engine
//  supporting both:
//    - 手动键 (Straight Key) with adaptive dit/dah timing & adjustable sidetone (300–2000 Hz)
//    - 自动键 (Automatic / Iambic Paddle Keyer) with dot/dash keys & adjustable speed (5–30 WPM)
//

import Combine
import Foundation
import os

enum MorseElement: Character, Equatable {
    case dot = "."
    case dash = "-"

    var visualSymbol: String {
        switch self {
        case .dot: return "·"
        case .dash: return "−"
        }
    }
}

enum MorseCodeTable {
    /// Standard International Morse Code mapping (letters A–Z, digits 0–9, punctuation).
    static let sequenceToText: [String: String] = [
        // Letters A-Z
        ".-": "A",
        "-...": "B",
        "-.-.": "C",
        "-..": "D",
        ".": "E",
        "..-.": "F",
        "--.": "G",
        "....": "H",
        "..": "I",
        ".---": "J",
        "-.-": "K",
        ".-..": "L",
        "--": "M",
        "-.": "N",
        "---": "O",
        ".--.": "P",
        "--.-": "Q",
        ".-.": "R",
        "...": "S",
        "-": "T",
        "..-": "U",
        "...-": "V",
        ".--": "W",
        "-..-": "X",
        "-.--": "Y",
        "--..": "Z",

        // Digits 0-9
        "-----": "0",
        ".----": "1",
        "..---": "2",
        "...--": "3",
        "....-": "4",
        ".....": "5",
        "-....": "6",
        "--...": "7",
        "---..": "8",
        "----.": "9",

        // Standard Punctuation
        ".-.-.-": ".",
        "--..--": ",",
        "..--..": "?",
        ".----.": "'",
        "-.-.--": "!",
        "-..-.": "/",
        "-.--.": "(",
        "-.--.-": ")",
        ".-...": "&",
        "---...": ":",
        "-.-.-.": ";",
        "-...-": "=",
        ".-.-.": "+",
        "-....-": "-",
        "..--.-": "_",
        ".-..-.": "\"",
        "...-..-": "$",
        ".--.-.": "@",
    ]

    static func decode(_ pattern: String) -> String? {
        sequenceToText[pattern]
    }

    static func visualDisplay(for pattern: String) -> String {
        var out = ""
        out.reserveCapacity(pattern.count)
        for ch in pattern {
            switch ch {
            case ".": out.append("·")
            case "-": out.append("−")
            default: out.append(ch)
            }
        }
        return out
    }
}

/// Adaptive straight-key element classifier & gap timing calculator.
struct MorseStraightKeyTiming {
    private(set) var estimatedDitMs: Double = 110.0

    var dotDashThresholdMs: Double {
        estimatedDitMs * 2.0
    }

    var characterGapMs: Double {
        min(620.0, max(280.0, estimatedDitMs * 3.2))
    }

    var wordGapMs: Double {
        min(1350.0, max(750.0, estimatedDitMs * 7.0))
    }

    mutating func classify(pressDurationMs: Double) -> MorseElement {
        let clampedPress = max(15.0, min(2000.0, pressDurationMs))
        if clampedPress < dotDashThresholdMs {
            // Gently adapt toward user's dit speed
            let sample = min(180.0, max(45.0, clampedPress))
            estimatedDitMs = estimatedDitMs * 0.8 + sample * 0.2
            return .dot
        } else {
            let sample = min(180.0, max(45.0, clampedPress / 3.0))
            estimatedDitMs = estimatedDitMs * 0.8 + sample * 0.2
            return .dash
        }
    }

    mutating func reset() {
        estimatedDitMs = 110.0
    }
}

/// Pure PARIS timing calculation for automatic / iambic keyer (5–30 WPM).
struct MorseAutomaticTiming {
    static func unitDurationMs(wpm: Int) -> Double {
        let clamped = min(30, max(5, wpm))
        return 1200.0 / Double(clamped)
    }

    static func elementDurationMs(_ element: MorseElement, wpm: Int) -> Double {
        let unit = unitDurationMs(wpm: wpm)
        return element == .dot ? unit : (unit * 3.0)
    }

    /// Remaining silence after the mandatory 1-unit inter-element space to complete a 3-unit character gap.
    static func remainingCharacterGapMs(wpm: Int) -> Double {
        let unit = unitDurationMs(wpm: wpm)
        return max(180.0, unit * 2.4)
    }

    /// Additional silence after a character commits before inserting a word space on the next character.
    static func wordSpaceDelayMs(wpm: Int) -> Double {
        let unit = unitDurationMs(wpm: wpm)
        return max(420.0, unit * 4.0)
    }
}

enum MorseKeyRole {
    case straight
    case dot
    case dash
}

final class MorseKeyerManager: ObservableObject {
    static let shared = MorseKeyerManager()

    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "MorseKeyer")

    /// Live UI feedback for Preferences / status inspection
    @Published private(set) var livePatternVisual: String = ""
    @Published private(set) var liveDecodedCandidate: String = ""
    @Published private(set) var recentDecodedText: String = ""

    /// Callbacks wired by VolleyInputController for synchronous IMK markedText / commit integration
    var activeIMKMarkedTextUpdater: ((String) -> Bool)? = nil
    var activeIMKCommitText: ((String) -> Bool)? = nil
    var activeIMKClearMarkedText: (() -> Void)? = nil

    private var currentPattern: String = ""
    private var straightTiming = MorseStraightKeyTiming()
    private var straightKeyDownUptimeNs: UInt64? = nil

    // Automatic / Iambic paddle keyer state
    private var dotPaddleHeld: Bool = false
    private var dashPaddleHeld: Bool = false
    private var latchedPaddleElement: MorseElement? = nil
    private var isSendingAutomaticElement: Bool = false
    private var lastSentAutomaticElement: MorseElement? = nil
    private var activeAutomaticConfig: MorseKeyboardConfig = MorseKeyboardConfig()

    // Timers (main queue)
    private var elementToneWorkItem: DispatchWorkItem? = nil
    private var elementGapWorkItem: DispatchWorkItem? = nil
    private var charCommitWorkItem: DispatchWorkItem? = nil
    private var wordSpaceWorkItem: DispatchWorkItem? = nil

    // Automatic word-space state: set after a word gap passes, inserted only when the next word begins
    private var pendingWordSpace: Bool = false
    private var lastCommitUptimeNs: UInt64 = 0

    private init() {}

    // MARK: - Public Key Entry Points (Main Thread)

    func handleKeyDown(role: MorseKeyRole, config: MorseKeyboardConfig) {
        let work = { [weak self] in
            guard let self else { return }
            switch role {
            case .straight:
                self.handleStraightKeyDown(config: config)
            case .dot:
                self.handlePaddleDown(.dot, config: config)
            case .dash:
                self.handlePaddleDown(.dash, config: config)
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func handleKeyUp(role: MorseKeyRole, config: MorseKeyboardConfig) {
        let work = { [weak self] in
            guard let self else { return }
            switch role {
            case .straight:
                self.handleStraightKeyUp(config: config)
            case .dot:
                self.handlePaddleUp(.dot)
            case .dash:
                self.handlePaddleUp(.dash)
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func reset(clearRecentText: Bool = false) {
        let work = { [weak self] in
            guard let self else { return }
            self.cancelAllTimers()
            MorseAudioSidetone.shared.setKeyDown(false, frequencyHz: self.activeAutomaticConfig.sidetoneFrequencyHz)
            self.straightKeyDownUptimeNs = nil
            self.dotPaddleHeld = false
            self.dashPaddleHeld = false
            self.latchedPaddleElement = nil
            self.isSendingAutomaticElement = false
            self.lastSentAutomaticElement = nil
            self.pendingWordSpace = false
            if !self.currentPattern.isEmpty {
                self.currentPattern.removeAll(keepingCapacity: true)
                self.activeIMKClearMarkedText?()
            }
            self.livePatternVisual = ""
            self.liveDecodedCandidate = ""
            if clearRecentText {
                self.recentDecodedText = ""
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    // MARK: - Straight Key (手动键)

    private func handleStraightKeyDown(config: MorseKeyboardConfig) {
        guard straightKeyDownUptimeNs == nil else { return }
        cancelCommitTimers()
        straightKeyDownUptimeNs = DispatchTime.now().uptimeNanoseconds
        MorseAudioSidetone.shared.setKeyDown(true, frequencyHz: config.sidetoneFrequencyHz)
    }

    private func handleStraightKeyUp(config: MorseKeyboardConfig) {
        MorseAudioSidetone.shared.setKeyDown(false, frequencyHz: config.sidetoneFrequencyHz)
        guard let downNs = straightKeyDownUptimeNs else { return }
        straightKeyDownUptimeNs = nil

        let now = DispatchTime.now().uptimeNanoseconds
        let durationMs = Double(now >= downNs ? (now - downNs) : 0) / 1_000_000.0
        let element = straightTiming.classify(pressDurationMs: durationMs)
        appendElement(element)

        scheduleCharacterCommit(
            afterMs: straightTiming.characterGapMs,
            wordSpaceAfterCommitMs: max(350.0, straightTiming.wordGapMs - straightTiming.characterGapMs)
        )
    }

    // MARK: - Automatic / Iambic Paddle Keyer (自动键)

    private func handlePaddleDown(_ element: MorseElement, config: MorseKeyboardConfig) {
        activeAutomaticConfig = config
        cancelCommitTimers()

        if element == .dot {
            dotPaddleHeld = true
        } else {
            dashPaddleHeld = true
        }

        if isSendingAutomaticElement {
            // Iambic memory latch: remember opposite paddle press during current element
            if lastSentAutomaticElement != element {
                latchedPaddleElement = element
            }
        } else {
            startAutomaticElement(element)
        }
    }

    private func handlePaddleUp(_ element: MorseElement) {
        if element == .dot {
            dotPaddleHeld = false
        } else {
            dashPaddleHeld = false
        }
    }

    private func startAutomaticElement(_ element: MorseElement) {
        elementToneWorkItem?.cancel()
        elementGapWorkItem?.cancel()

        isSendingAutomaticElement = true
        lastSentAutomaticElement = element
        let wpm = activeAutomaticConfig.speedWPM
        let toneMs = MorseAutomaticTiming.elementDurationMs(element, wpm: wpm)
        let gapMs = MorseAutomaticTiming.unitDurationMs(wpm: wpm)

        MorseAudioSidetone.shared.setKeyDown(true, frequencyHz: activeAutomaticConfig.sidetoneFrequencyHz)
        appendElement(element)

        let toneWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            MorseAudioSidetone.shared.setKeyDown(false, frequencyHz: self.activeAutomaticConfig.sidetoneFrequencyHz)

            let gapWork = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.finishAutomaticElementGap()
            }
            self.elementGapWorkItem = gapWork
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(gapMs.rounded())), execute: gapWork)
        }
        elementToneWorkItem = toneWork
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(toneMs.rounded())), execute: toneWork)
    }

    private func finishAutomaticElementGap() {
        let next: MorseElement?
        if let latched = latchedPaddleElement {
            latchedPaddleElement = nil
            next = latched
        } else if dotPaddleHeld && dashPaddleHeld {
            next = (lastSentAutomaticElement == .dot) ? .dash : .dot
        } else if dotPaddleHeld {
            next = .dot
        } else if dashPaddleHeld {
            next = .dash
        } else {
            next = nil
        }

        if let next {
            startAutomaticElement(next)
        } else {
            isSendingAutomaticElement = false
            let wpm = activeAutomaticConfig.speedWPM
            scheduleCharacterCommit(
                afterMs: MorseAutomaticTiming.remainingCharacterGapMs(wpm: wpm),
                wordSpaceAfterCommitMs: MorseAutomaticTiming.wordSpaceDelayMs(wpm: wpm)
            )
        }
    }

    // MARK: - Pattern Buffering, Live Preview & Commit

    private func appendElement(_ element: MorseElement) {
        // Guard against runaway invalid pattern lengths
        if currentPattern.count >= 8 {
            currentPattern.removeAll(keepingCapacity: true)
        }
        currentPattern.append(element.rawValue)

        let visual = MorseCodeTable.visualDisplay(for: currentPattern)
        let decoded = MorseCodeTable.decode(currentPattern) ?? ""
        livePatternVisual = visual
        liveDecodedCandidate = decoded

        // Update live markedText in the active IMK client if available (when not inside Preferences window)
        if !SettingsWindowController.shared.isWindowKey {
            let markedDisplay = decoded.isEmpty ? visual : "\(visual)[\(decoded)]"
            _ = activeIMKMarkedTextUpdater?(markedDisplay)
        }
    }

    private func scheduleCharacterCommit(afterMs: Double, wordSpaceAfterCommitMs: Double) {
        cancelCommitTimers()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.commitCurrentPattern(wordSpaceAfterCommitMs: wordSpaceAfterCommitMs)
        }
        charCommitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(afterMs.rounded())), execute: work)
    }

    private func commitCurrentPattern(wordSpaceAfterCommitMs: Double) {
        let pattern = currentPattern
        currentPattern.removeAll(keepingCapacity: true)
        livePatternVisual = ""
        liveDecodedCandidate = ""

        guard !pattern.isEmpty else { return }

        guard let decoded = MorseCodeTable.decode(pattern) else {
            // Invalid Morse sequence: clear marked text so only valid decoded characters appear
            if !SettingsWindowController.shared.isWindowKey {
                activeIMKClearMarkedText?()
            }
            return
        }

        let now = DispatchTime.now().uptimeNanoseconds
        let shouldPrependSpace = pendingWordSpace && lastCommitUptimeNs > 0 && (now - lastCommitUptimeNs) < 15_000_000_000
        pendingWordSpace = false
        lastCommitUptimeNs = now

        let outputText = shouldPrependSpace ? (" " + decoded) : decoded

        // Update Preferences live test readout
        recentDecodedText.append(outputText)
        if recentDecodedText.count > 48 {
            recentDecodedText = String(recentDecodedText.suffix(48))
        }

        // Emit into active document when outside Preferences window
        if !SettingsWindowController.shared.isWindowKey {
            if let committer = activeIMKCommitText, committer(outputText) {
                Self.logger.debug("Morse committed via IMK: \(outputText, privacy: .public)")
            } else {
                MacroExecutionManager.shared.insertTextViaUnicodeCGEvent(outputText)
            }
        }

        // Schedule word-space marker if user pauses before the next word
        let spaceWork = DispatchWorkItem { [weak self] in
            self?.pendingWordSpace = true
        }
        wordSpaceWorkItem = spaceWork
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(wordSpaceAfterCommitMs.rounded())), execute: spaceWork)
    }

    private func cancelCommitTimers() {
        charCommitWorkItem?.cancel()
        charCommitWorkItem = nil
        wordSpaceWorkItem?.cancel()
        wordSpaceWorkItem = nil
    }

    private func cancelAllTimers() {
        elementToneWorkItem?.cancel()
        elementToneWorkItem = nil
        elementGapWorkItem?.cancel()
        elementGapWorkItem = nil
        cancelCommitTimers()
    }
}
