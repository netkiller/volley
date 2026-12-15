//
//  VolleySettings.swift
//  volley
//
//  Observable persistent settings backed by UserDefaults.
//

import Combine
import Foundation

enum CapsLockBehavior: String, CaseIterable, Identifiable {
    /// Caps Lock ON switches Volley to lowercase English (Shift produces uppercase), Caps Lock OFF returns to Chinese.
    case switchToLowercaseEnglish
    /// Caps Lock ON switches Volley to uppercase English, Caps Lock OFF returns to Chinese.
    case switchToUppercaseEnglish
    /// Do not override Caps Lock letter casing; treat Caps Lock ON as native uppercase pass-through.
    case systemDefault

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .switchToLowercaseEnglish:
            return "切换中/英（小写英文，按 Shift 输入大写）"
        case .switchToUppercaseEnglish:
            return "切换中/英（大写英文）"
        case .systemDefault:
            return "系统默认（大写锁定直通）"
        }
    }
}

enum SwitchToEnglishCommitBehavior: String, CaseIterable, Identifiable {
    case commitRawASCII
    case commitHighlightedCandidate
    case clearBuffer

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .commitRawASCII:
            return "上屏原始英文字母"
        case .commitHighlightedCandidate:
            return "上屏当前高亮候选词"
        case .clearBuffer:
            return "清空未上屏内容"
        }
    }
}

final class VolleySettings: ObservableObject {
    static let shared = VolleySettings()

    private enum Keys {
        static let inputMode = "volley.inputMode"
        static let shuangpinScheme = "volley.shuangpinScheme"
        static let pinyinKeyboardLayout = "volley.pinyinKeyboardLayout"
        static let enableChordInput = "volley.enableChordInput"
        static let chordWindowMs = "volley.chordWindowMs"
        static let enableChordAutoReorder = "volley.enableChordAutoReorder"
        static let enableUserLearning = "volley.enableUserLearning"
        static let enableAutoLearnPhrase = "volley.enableAutoLearnPhrase"
        static let capsLockBehavior = "volley.capsLockBehavior"
        static let enableShiftToggle = "volley.enableShiftToggle"
        static let switchToEnglishCommitBehavior = "volley.switchToEnglishCommitBehavior"
        static let pageSize = "volley.pageSize"
        static let showModeHUD = "volley.showModeHUD"
    }

    private let defaults: UserDefaults

    @Published var inputMode: VolleyInputMode {
        didSet { defaults.set(inputMode.rawValue, forKey: Keys.inputMode) }
    }

    @Published var shuangpinScheme: ShuangpinScheme {
        didSet { defaults.set(shuangpinScheme.rawValue, forKey: Keys.shuangpinScheme) }
    }

    @Published var pinyinKeyboardLayout: PinyinKeyboardLayout {
        didSet { defaults.set(pinyinKeyboardLayout.rawValue, forKey: Keys.pinyinKeyboardLayout) }
    }

    @Published var enableChordInput: Bool {
        didSet { defaults.set(enableChordInput, forKey: Keys.enableChordInput) }
    }

    @Published var chordWindowMs: Int {
        didSet { defaults.set(chordWindowMs, forKey: Keys.chordWindowMs) }
    }

    @Published var enableChordAutoReorder: Bool {
        didSet { defaults.set(enableChordAutoReorder, forKey: Keys.enableChordAutoReorder) }
    }

    @Published var enableUserLearning: Bool {
        didSet { defaults.set(enableUserLearning, forKey: Keys.enableUserLearning) }
    }

    @Published var enableAutoLearnPhrase: Bool {
        didSet { defaults.set(enableAutoLearnPhrase, forKey: Keys.enableAutoLearnPhrase) }
    }

    @Published var capsLockBehavior: CapsLockBehavior {
        didSet { defaults.set(capsLockBehavior.rawValue, forKey: Keys.capsLockBehavior) }
    }

    @Published var enableShiftToggle: Bool {
        didSet { defaults.set(enableShiftToggle, forKey: Keys.enableShiftToggle) }
    }

    @Published var switchToEnglishCommitBehavior: SwitchToEnglishCommitBehavior {
        didSet { defaults.set(switchToEnglishCommitBehavior.rawValue, forKey: Keys.switchToEnglishCommitBehavior) }
    }

    @Published var pageSize: Int {
        didSet { defaults.set(pageSize, forKey: Keys.pageSize) }
    }

    @Published var showModeHUD: Bool {
        didSet { defaults.set(showModeHUD, forKey: Keys.showModeHUD) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        if let raw = defaults.string(forKey: Keys.inputMode),
           let parsed = VolleyInputMode(rawValue: raw) {
            self.inputMode = parsed
        } else {
            self.inputMode = .shuangpin
        }

        if let raw = defaults.string(forKey: Keys.shuangpinScheme),
           let parsed = ShuangpinScheme(rawValue: raw) {
            self.shuangpinScheme = parsed
        } else {
            self.shuangpinScheme = .microsoft
        }

        if let raw = defaults.string(forKey: Keys.pinyinKeyboardLayout),
           let parsed = PinyinKeyboardLayout(rawValue: raw) {
            self.pinyinKeyboardLayout = parsed
        } else {
            self.pinyinKeyboardLayout = .qwerty
        }

        if defaults.object(forKey: Keys.enableChordInput) == nil {
            self.enableChordInput = true
        } else {
            self.enableChordInput = defaults.bool(forKey: Keys.enableChordInput)
        }

        let storedWindow = defaults.integer(forKey: Keys.chordWindowMs)
        self.chordWindowMs = (30...120).contains(storedWindow) ? storedWindow : 55

        if defaults.object(forKey: Keys.enableChordAutoReorder) == nil {
            self.enableChordAutoReorder = true
        } else {
            self.enableChordAutoReorder = defaults.bool(forKey: Keys.enableChordAutoReorder)
        }

        if defaults.object(forKey: Keys.enableUserLearning) == nil {
            self.enableUserLearning = true
        } else {
            self.enableUserLearning = defaults.bool(forKey: Keys.enableUserLearning)
        }

        if defaults.object(forKey: Keys.enableAutoLearnPhrase) == nil {
            self.enableAutoLearnPhrase = true
        } else {
            self.enableAutoLearnPhrase = defaults.bool(forKey: Keys.enableAutoLearnPhrase)
        }

        if let raw = defaults.string(forKey: Keys.capsLockBehavior),
           let parsed = CapsLockBehavior(rawValue: raw) {
            self.capsLockBehavior = parsed
        } else {
            self.capsLockBehavior = .switchToLowercaseEnglish
        }

        if defaults.object(forKey: Keys.enableShiftToggle) == nil {
            // Default OFF to match Apple's Caps Lock 中/英 switching behavior
            self.enableShiftToggle = false
        } else {
            self.enableShiftToggle = defaults.bool(forKey: Keys.enableShiftToggle)
        }

        if let raw = defaults.string(forKey: Keys.switchToEnglishCommitBehavior),
           let parsed = SwitchToEnglishCommitBehavior(rawValue: raw) {
            self.switchToEnglishCommitBehavior = parsed
        } else {
            self.switchToEnglishCommitBehavior = .commitRawASCII
        }

        let storedPageSize = defaults.integer(forKey: Keys.pageSize)
        self.pageSize = (5...9).contains(storedPageSize) ? storedPageSize : 5

        if defaults.object(forKey: Keys.showModeHUD) == nil {
            self.showModeHUD = true
        } else {
            self.showModeHUD = defaults.bool(forKey: Keys.showModeHUD)
        }
    }
}
