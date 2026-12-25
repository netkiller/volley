//
//  VolleySettings.swift
//  volley
//
//  Observable persistent settings backed by UserDefaults.
//

import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import os

enum KeyboardInputRole: String, Codable, CaseIterable, Identifiable {
    case english
    case chinese
    case macro
    case morse

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .english:
            return "英文输入"
        case .chinese:
            return "中文输入"
        case .macro:
            return "宏定义输入"
        case .morse:
            return "摩尔斯码"
        }
    }
}

enum MorseKeyerMode: String, Codable, CaseIterable, Identifiable {
    case straight
    case automatic

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .straight:
            return "手动键"
        case .automatic:
            return "自动键"
        }
    }
}

struct MorseKeyBinding: Codable, Equatable {
    var keyCode: UInt16
    var hidUsage: UInt32
    var modifierRawValue: UInt
    var keyDisplayName: String

    init(
        keyCode: UInt16,
        hidUsage: UInt32 = 0,
        modifierRawValue: UInt = 0,
        keyDisplayName: String? = nil
    ) {
        self.keyCode = keyCode
        self.hidUsage = hidUsage
        self.modifierRawValue = modifierRawValue
        self.keyDisplayName = keyDisplayName
            ?? HIDKeyMapping.formatShortcut(
                keyCode: keyCode,
                modifiers: NSEvent.ModifierFlags(rawValue: modifierRawValue),
                hidUsage: hidUsage
            )
    }

    func matches(keyCode: UInt16, hidUsage: UInt32?, modifiers: NSEvent.ModifierFlags) -> Bool {
        let modRaw = HIDKeyMapping.normalizedModifierRawValue(modifiers)
        guard modifierRawValue == modRaw else { return false }
        if self.keyCode == keyCode {
            return true
        }
        if let hidUsage, hidUsage != 0, self.hidUsage == hidUsage {
            return true
        }
        return false
    }
}

struct MorseKeyboardConfig: Codable, Equatable {
    var mode: MorseKeyerMode
    /// 手动键：电键按键
    var straightKey: MorseKeyBinding?
    /// 拍频（侧音音调），300...2000 Hz
    var sidetoneFrequencyHz: Int
    /// 自动键：点键 (.)
    var dotKey: MorseKeyBinding?
    /// 自动键：划键 (-)
    var dashKey: MorseKeyBinding?
    /// 自动键：速度，5...30 WPM
    var speedWPM: Int

    init(
        mode: MorseKeyerMode = .straight,
        straightKey: MorseKeyBinding? = nil,
        sidetoneFrequencyHz: Int = 700,
        dotKey: MorseKeyBinding? = nil,
        dashKey: MorseKeyBinding? = nil,
        speedWPM: Int = 15
    ) {
        self.mode = mode
        self.straightKey = straightKey
        self.sidetoneFrequencyHz = min(2000, max(300, sidetoneFrequencyHz))
        self.dotKey = dotKey
        self.dashKey = dashKey
        self.speedWPM = min(30, max(5, speedWPM))
    }

    private enum CodingKeys: String, CodingKey {
        case mode, straightKey, sidetoneFrequencyHz, dotKey, dashKey, speedWPM
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.mode = try c.decodeIfPresent(MorseKeyerMode.self, forKey: .mode) ?? .straight
        self.straightKey = try c.decodeIfPresent(MorseKeyBinding.self, forKey: .straightKey)
        let hz = try c.decodeIfPresent(Int.self, forKey: .sidetoneFrequencyHz) ?? 700
        self.sidetoneFrequencyHz = min(2000, max(300, hz))
        self.dotKey = try c.decodeIfPresent(MorseKeyBinding.self, forKey: .dotKey)
        self.dashKey = try c.decodeIfPresent(MorseKeyBinding.self, forKey: .dashKey)
        let wpm = try c.decodeIfPresent(Int.self, forKey: .speedWPM) ?? 15
        self.speedWPM = min(30, max(5, wpm))
    }
}

enum MacroActionType: String, Codable, CaseIterable, Identifiable {
    case insertText
    case functionKey
    case runScript

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .insertText:
            return "输入文本"
        case .functionKey:
            return "功能键"
        case .runScript:
            return "运行脚本"
        }
    }

    var sfSymbolName: String {
        switch self {
        case .insertText:
            return "text.cursor"
        case .functionKey:
            return "command.square"
        case .runScript:
            return "terminal"
        }
    }
}

enum MacroFunctionKey: String, Codable, CaseIterable, Identifiable {
    // Common editing shortcuts
    case copy
    case paste
    case cut
    case undo
    case redo
    case selectAll
    case save
    case find
    case screenshotClipboard

    // Media & system controls
    case volumeUp
    case volumeDown
    case mute
    case playPause
    case nextTrack
    case previousTrack
    case brightnessUp
    case brightnessDown

    // Window & system shortcuts
    case lockScreen
    case switchApp
    case closeWindow
    case newTab
    case reloadPage

    // Standard keys & F-keys
    case enter
    case escape
    case backspace
    case tab
    case space
    case f1
    case f2
    case f3
    case f4
    case f5
    case f6
    case f7
    case f8
    case f9
    case f10
    case f11
    case f12

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .copy: return "复制 (⌘C)"
        case .paste: return "粘贴 (⌘V)"
        case .cut: return "剪切 (⌘X)"
        case .undo: return "撤销 (⌘Z)"
        case .redo: return "重做 (⇧⌘Z)"
        case .selectAll: return "全选 (⌘A)"
        case .save: return "保存 (⌘S)"
        case .find: return "查找 (⌘F)"
        case .screenshotClipboard: return "区域截图到剪贴板 (⌃⇧⌘4)"

        case .volumeUp: return "音量增大"
        case .volumeDown: return "音量减小"
        case .mute: return "静音切换"
        case .playPause: return "播放 / 暂停"
        case .nextTrack: return "下一曲"
        case .previousTrack: return "上一曲"
        case .brightnessUp: return "屏幕亮度增加"
        case .brightnessDown: return "屏幕亮度降低"

        case .lockScreen: return "锁定屏幕 (⌃⌘Q)"
        case .switchApp: return "切换应用 (⌘Tab)"
        case .closeWindow: return "关闭标签/窗口 (⌘W)"
        case .newTab: return "新建标签页 (⌘T)"
        case .reloadPage: return "刷新页面 (⌘R)"

        case .enter: return "回车 (↩)"
        case .escape: return "退出 (⎋)"
        case .backspace: return "退格 (⌫)"
        case .tab: return "制表符 (⇥)"
        case .space: return "空格 (Space)"
        case .f1: return "F1"
        case .f2: return "F2"
        case .f3: return "F3"
        case .f4: return "F4"
        case .f5: return "F5"
        case .f6: return "F6"
        case .f7: return "F7"
        case .f8: return "F8"
        case .f9: return "F9"
        case .f10: return "F10"
        case .f11: return "F11"
        case .f12: return "F12"
        }
    }

    enum SynthesisAction {
        case virtualKey(keyCode: CGKeyCode, flags: CGEventFlags)
        case systemMediaKey(nxKeyType: Int32)
    }

    var synthesisAction: SynthesisAction {
        switch self {
        case .copy: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_C), flags: .maskCommand)
        case .paste: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
        case .cut: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_X), flags: .maskCommand)
        case .undo: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_Z), flags: .maskCommand)
        case .redo: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_Z), flags: [.maskCommand, .maskShift])
        case .selectAll: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_A), flags: .maskCommand)
        case .save: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_S), flags: .maskCommand)
        case .find: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_F), flags: .maskCommand)
        case .screenshotClipboard: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_4), flags: [.maskControl, .maskShift, .maskCommand])

        case .volumeUp: return .systemMediaKey(nxKeyType: 0)        // NX_KEYTYPE_SOUND_UP
        case .volumeDown: return .systemMediaKey(nxKeyType: 1)      // NX_KEYTYPE_SOUND_DOWN
        case .mute: return .systemMediaKey(nxKeyType: 7)            // NX_KEYTYPE_MUTE
        case .playPause: return .systemMediaKey(nxKeyType: 16)      // NX_KEYTYPE_PLAY
        case .nextTrack: return .systemMediaKey(nxKeyType: 17)      // NX_KEYTYPE_NEXT
        case .previousTrack: return .systemMediaKey(nxKeyType: 18)  // NX_KEYTYPE_PREVIOUS
        case .brightnessUp: return .systemMediaKey(nxKeyType: 2)    // NX_KEYTYPE_BRIGHTNESS_UP
        case .brightnessDown: return .systemMediaKey(nxKeyType: 3)  // NX_KEYTYPE_BRIGHTNESS_DOWN

        case .lockScreen: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_Q), flags: [.maskControl, .maskCommand])
        case .switchApp: return .virtualKey(keyCode: CGKeyCode(kVK_Tab), flags: .maskCommand)
        case .closeWindow: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_W), flags: .maskCommand)
        case .newTab: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_T), flags: .maskCommand)
        case .reloadPage: return .virtualKey(keyCode: CGKeyCode(kVK_ANSI_R), flags: .maskCommand)

        case .enter: return .virtualKey(keyCode: CGKeyCode(kVK_Return), flags: [])
        case .escape: return .virtualKey(keyCode: CGKeyCode(kVK_Escape), flags: [])
        case .backspace: return .virtualKey(keyCode: CGKeyCode(kVK_Delete), flags: [])
        case .tab: return .virtualKey(keyCode: CGKeyCode(kVK_Tab), flags: [])
        case .space: return .virtualKey(keyCode: CGKeyCode(kVK_Space), flags: [])
        case .f1: return .virtualKey(keyCode: CGKeyCode(kVK_F1), flags: [])
        case .f2: return .virtualKey(keyCode: CGKeyCode(kVK_F2), flags: [])
        case .f3: return .virtualKey(keyCode: CGKeyCode(kVK_F3), flags: [])
        case .f4: return .virtualKey(keyCode: CGKeyCode(kVK_F4), flags: [])
        case .f5: return .virtualKey(keyCode: CGKeyCode(kVK_F5), flags: [])
        case .f6: return .virtualKey(keyCode: CGKeyCode(kVK_F6), flags: [])
        case .f7: return .virtualKey(keyCode: CGKeyCode(kVK_F7), flags: [])
        case .f8: return .virtualKey(keyCode: CGKeyCode(kVK_F8), flags: [])
        case .f9: return .virtualKey(keyCode: CGKeyCode(kVK_F9), flags: [])
        case .f10: return .virtualKey(keyCode: CGKeyCode(kVK_F10), flags: [])
        case .f11: return .virtualKey(keyCode: CGKeyCode(kVK_F11), flags: [])
        case .f12: return .virtualKey(keyCode: CGKeyCode(kVK_F12), flags: [])
        }
    }
}

struct KeyboardMacro: Codable, Identifiable, Equatable {
    static let maxInsertTextLength: Int = 255
    static let customFunctionKeyID: String = "__custom__"

    /// Clamps macro output text to 255 Unicode characters (extended grapheme clusters),
    /// preserving all Unicode symbols, surrogate pairs, and multi-codepoint emojis intact.
    static func clampedInsertText(_ text: String) -> String {
        guard text.count > maxInsertTextLength else { return text }
        return String(text.prefix(maxInsertTextLength))
    }

    var id: UUID
    var keyCode: UInt16
    var hidUsage: UInt32
    var modifierRawValue: UInt
    var keyDisplayName: String
    /// Optional target application bundle identifier (`nil` or empty = global across all apps).
    var targetAppBundleID: String?
    /// Cached display name of the target application (e.g. "终端", "Safari 浏览器").
    var targetAppName: String?
    var actionType: MacroActionType
    var outputText: String
    var functionKeyID: String
    var customFunctionKeyCode: UInt16?
    var customFunctionModifierRawValue: UInt
    var customFunctionKeyDisplayName: String?
    var scriptCommand: String

    init(
        id: UUID = UUID(),
        keyCode: UInt16,
        hidUsage: UInt32 = 0,
        modifierRawValue: UInt = 0,
        keyDisplayName: String,
        targetAppBundleID: String? = nil,
        targetAppName: String? = nil,
        actionType: MacroActionType = .insertText,
        outputText: String = "",
        functionKeyID: String = KeyboardMacro.customFunctionKeyID,
        customFunctionKeyCode: UInt16? = nil,
        customFunctionModifierRawValue: UInt = 0,
        customFunctionKeyDisplayName: String? = nil,
        scriptCommand: String = ""
    ) {
        self.id = id
        self.keyCode = keyCode
        self.hidUsage = hidUsage
        self.modifierRawValue = modifierRawValue
        self.keyDisplayName = keyDisplayName
        let trimmedBundleID = targetAppBundleID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetAppBundleID = (trimmedBundleID?.isEmpty == false) ? trimmedBundleID : nil
        let trimmedAppName = targetAppName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetAppName = (self.targetAppBundleID != nil && trimmedAppName?.isEmpty == false) ? trimmedAppName : nil
        self.actionType = actionType
        self.outputText = Self.clampedInsertText(outputText)
        self.functionKeyID = functionKeyID
        self.customFunctionKeyCode = customFunctionKeyCode
        self.customFunctionModifierRawValue = HIDKeyMapping.normalizedModifierRawValue(
            NSEvent.ModifierFlags(rawValue: customFunctionModifierRawValue)
        )
        self.customFunctionKeyDisplayName = customFunctionKeyDisplayName
        self.scriptCommand = scriptCommand
    }

    private enum CodingKeys: String, CodingKey {
        case id, keyCode, hidUsage, modifierRawValue, keyDisplayName
        case targetAppBundleID, targetAppName
        case actionType, outputText, functionKeyID
        case customFunctionKeyCode, customFunctionModifierRawValue, customFunctionKeyDisplayName
        case scriptCommand
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.keyCode = try container.decode(UInt16.self, forKey: .keyCode)
        self.hidUsage = try container.decodeIfPresent(UInt32.self, forKey: .hidUsage) ?? 0
        self.modifierRawValue = try container.decodeIfPresent(UInt.self, forKey: .modifierRawValue) ?? 0
        self.keyDisplayName = try container.decodeIfPresent(String.self, forKey: .keyDisplayName)
            ?? HIDKeyMapping.formatShortcut(keyCode: self.keyCode, modifiers: NSEvent.ModifierFlags(rawValue: self.modifierRawValue))
        let rawBundleID = try container.decodeIfPresent(String.self, forKey: .targetAppBundleID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetAppBundleID = (rawBundleID?.isEmpty == false) ? rawBundleID : nil
        let rawAppName = try container.decodeIfPresent(String.self, forKey: .targetAppName)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetAppName = (self.targetAppBundleID != nil && rawAppName?.isEmpty == false) ? rawAppName : nil
        self.actionType = try container.decodeIfPresent(MacroActionType.self, forKey: .actionType) ?? .insertText
        self.outputText = Self.clampedInsertText(try container.decodeIfPresent(String.self, forKey: .outputText) ?? "")
        self.functionKeyID = try container.decodeIfPresent(String.self, forKey: .functionKeyID) ?? MacroFunctionKey.copy.rawValue
        self.customFunctionKeyCode = try container.decodeIfPresent(UInt16.self, forKey: .customFunctionKeyCode)
        let rawCustomMod = try container.decodeIfPresent(UInt.self, forKey: .customFunctionModifierRawValue) ?? 0
        self.customFunctionModifierRawValue = HIDKeyMapping.normalizedModifierRawValue(
            NSEvent.ModifierFlags(rawValue: rawCustomMod)
        )
        self.customFunctionKeyDisplayName = try container.decodeIfPresent(String.self, forKey: .customFunctionKeyDisplayName)
        self.scriptCommand = try container.decodeIfPresent(String.self, forKey: .scriptCommand) ?? ""
    }

    var normalizedTargetBundleID: String? {
        guard let raw = targetAppBundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw.lowercased()
    }

    var isGlobalScope: Bool {
        normalizedTargetBundleID == nil
    }

    var scopeDisplayName: String {
        if let name = targetAppName, !name.isEmpty {
            return name
        }
        if let bid = targetAppBundleID, !bid.isEmpty {
            return bid
        }
        return "全局"
    }

    var isCustomFunctionKey: Bool {
        functionKeyID == Self.customFunctionKeyID && customFunctionKeyCode != nil
    }

    var resolvedFunctionKey: MacroFunctionKey? {
        guard functionKeyID != Self.customFunctionKeyID else { return nil }
        return MacroFunctionKey(rawValue: functionKeyID)
    }

    var formattedCustomFunctionKey: String {
        if let display = customFunctionKeyDisplayName, !display.isEmpty {
            return display
        }
        guard let code = customFunctionKeyCode else { return "自定义" }
        return HIDKeyMapping.formatShortcut(
            keyCode: code,
            modifiers: NSEvent.ModifierFlags(rawValue: customFunctionModifierRawValue)
        )
    }

    var actionSummary: String {
        switch actionType {
        case .insertText:
            return outputText
        case .functionKey:
            if isCustomFunctionKey {
                return "自定义 (\(formattedCustomFunctionKey))"
            }
            return resolvedFunctionKey?.displayTitle ?? functionKeyID
        case .runScript:
            return scriptCommand
        }
    }

    var isStandaloneModifierTrigger: Bool {
        modifierRawValue == 0 && HIDKeyMapping.isModifierKeyCode(keyCode)
    }
}

struct KeyboardAssignmentProfile: Codable, Identifiable, Equatable {
    var id: String
    var lastKnownName: String
    var vendorID: Int
    var productID: Int
    var role: KeyboardInputRole
    var macros: [KeyboardMacro]
    var morseConfig: MorseKeyboardConfig

    init(
        id: String,
        lastKnownName: String,
        vendorID: Int = 0,
        productID: Int = 0,
        role: KeyboardInputRole = .chinese,
        macros: [KeyboardMacro] = [],
        morseConfig: MorseKeyboardConfig = MorseKeyboardConfig()
    ) {
        self.id = id
        self.lastKnownName = lastKnownName
        self.vendorID = vendorID
        self.productID = productID
        self.role = role
        self.macros = macros
        self.morseConfig = morseConfig
    }

    private enum CodingKeys: String, CodingKey {
        case id, lastKnownName, vendorID, productID, role, macros, morseConfig
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.lastKnownName = try c.decodeIfPresent(String.self, forKey: .lastKnownName) ?? ""
        self.vendorID = try c.decodeIfPresent(Int.self, forKey: .vendorID) ?? 0
        self.productID = try c.decodeIfPresent(Int.self, forKey: .productID) ?? 0
        self.role = try c.decodeIfPresent(KeyboardInputRole.self, forKey: .role) ?? .chinese
        self.macros = try c.decodeIfPresent([KeyboardMacro].self, forKey: .macros) ?? []
        self.morseConfig = try c.decodeIfPresent(MorseKeyboardConfig.self, forKey: .morseConfig) ?? MorseKeyboardConfig()
    }
}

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
        static let enableEnglishPrediction = "volley.enableEnglishPrediction"
        static let passThroughTabInIDEs = "volley.passThroughTabInIDEs"
        static let autoDisableSystemCapsLockSwitch = "volley.autoDisableSystemCapsLockSwitch"
        static let inheritInputSourceAcrossWindows = "volley.inheritInputSourceAcrossWindows"
        static let preventAccidentalABCSwitch = "volley.preventAccidentalABCSwitch"
        static let enableAICompletion = "volley.enableAICompletion"
        static let selectedLLMModelID = "volley.selectedLLMModelID"
        static let customLLMModelPath = "volley.customLLMModelPath"
        static let llmDownloadMirror = "volley.llmDownloadMirror"
        static let llmDebounceMs = "volley.llmDebounceMs"
        static let llmMaxChars = "volley.llmMaxChars"
        static let llmAcceptKey = "volley.llmAcceptKey"
        static let llmIdleUnloadMinutes = "volley.llmIdleUnloadMinutes"
        static let keyboardProfiles = "volley.keyboardProfiles"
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

    @Published var enableEnglishPrediction: Bool {
        didSet { defaults.set(enableEnglishPrediction, forKey: Keys.enableEnglishPrediction) }
    }

    /// When true, IDEs (IntelliJ IDEA, Xcode, VS Code, etc.) pass Tab straight through to the IDE
    /// instead of accepting Volley's English word prediction / AI continuation. Terminals always pass Tab through.
    @Published var passThroughTabInIDEs: Bool {
        didSet { defaults.set(passThroughTabInIDEs, forKey: Keys.passThroughTabInIDEs) }
    }

    @Published var autoDisableSystemCapsLockSwitch: Bool {
        didSet { defaults.set(autoDisableSystemCapsLockSwitch, forKey: Keys.autoDisableSystemCapsLockSwitch) }
    }

    @Published var inheritInputSourceAcrossWindows: Bool {
        didSet { defaults.set(inheritInputSourceAcrossWindows, forKey: Keys.inheritInputSourceAcrossWindows) }
    }

    @Published var preventAccidentalABCSwitch: Bool {
        didSet { defaults.set(preventAccidentalABCSwitch, forKey: Keys.preventAccidentalABCSwitch) }
    }

    @Published var enableAICompletion: Bool {
        didSet { defaults.set(enableAICompletion, forKey: Keys.enableAICompletion) }
    }

    @Published var selectedLLMModelID: String {
        didSet { defaults.set(selectedLLMModelID, forKey: Keys.selectedLLMModelID) }
    }

    @Published var customLLMModelPath: String {
        didSet { defaults.set(customLLMModelPath, forKey: Keys.customLLMModelPath) }
    }

    @Published var llmDownloadMirror: LLMDownloadMirror {
        didSet { defaults.set(llmDownloadMirror.rawValue, forKey: Keys.llmDownloadMirror) }
    }

    @Published var llmDebounceMs: Int {
        didSet { defaults.set(llmDebounceMs, forKey: Keys.llmDebounceMs) }
    }

    @Published var llmMaxChars: Int {
        didSet { defaults.set(llmMaxChars, forKey: Keys.llmMaxChars) }
    }

    @Published var llmAcceptKey: LLMAcceptKey {
        didSet { defaults.set(llmAcceptKey.rawValue, forKey: Keys.llmAcceptKey) }
    }

    @Published var llmIdleUnloadMinutes: Int {
        didSet { defaults.set(llmIdleUnloadMinutes, forKey: Keys.llmIdleUnloadMinutes) }
    }

    @Published var keyboardProfiles: [String: KeyboardAssignmentProfile] {
        didSet {
            if let data = try? JSONEncoder().encode(keyboardProfiles) {
                defaults.set(data, forKey: Keys.keyboardProfiles)
            }
        }
    }

    var activeLLMModelURL: URL? {
        LLMModelCatalog.resolvedModelURL(
            selectedModelID: selectedLLMModelID,
            customModelPath: customLLMModelPath
        )
    }

    var activeLLMModelDisplayName: String {
        LLMModelCatalog.resolvedModelDisplayName(
            selectedModelID: selectedLLMModelID,
            customModelPath: customLLMModelPath
        )
    }

    var activeLLMIsBaseModel: Bool {
        LLMModelCatalog.preset(id: selectedLLMModelID)?.isBaseModel ?? false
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
            // Default ON so users can always toggle Volley's own Chinese/English mode reliably
            self.enableShiftToggle = true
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

        if defaults.object(forKey: Keys.enableEnglishPrediction) == nil {
            self.enableEnglishPrediction = true
        } else {
            self.enableEnglishPrediction = defaults.bool(forKey: Keys.enableEnglishPrediction)
        }

        if defaults.object(forKey: Keys.passThroughTabInIDEs) == nil {
            self.passThroughTabInIDEs = false
        } else {
            self.passThroughTabInIDEs = defaults.bool(forKey: Keys.passThroughTabInIDEs)
        }

        if defaults.object(forKey: Keys.autoDisableSystemCapsLockSwitch) == nil {
            self.autoDisableSystemCapsLockSwitch = true
        } else {
            self.autoDisableSystemCapsLockSwitch = defaults.bool(forKey: Keys.autoDisableSystemCapsLockSwitch)
        }

        if defaults.object(forKey: Keys.inheritInputSourceAcrossWindows) == nil {
            self.inheritInputSourceAcrossWindows = true
        } else {
            self.inheritInputSourceAcrossWindows = defaults.bool(forKey: Keys.inheritInputSourceAcrossWindows)
        }

        if defaults.object(forKey: Keys.preventAccidentalABCSwitch) == nil {
            self.preventAccidentalABCSwitch = true
        } else {
            self.preventAccidentalABCSwitch = defaults.bool(forKey: Keys.preventAccidentalABCSwitch)
        }

        if defaults.object(forKey: Keys.enableAICompletion) == nil {
            self.enableAICompletion = false
        } else {
            self.enableAICompletion = defaults.bool(forKey: Keys.enableAICompletion)
        }

        if let storedModelID = defaults.string(forKey: Keys.selectedLLMModelID), !storedModelID.isEmpty {
            self.selectedLLMModelID = storedModelID
        } else {
            self.selectedLLMModelID = LLMModelCatalog.defaultPresetID
        }

        self.customLLMModelPath = defaults.string(forKey: Keys.customLLMModelPath) ?? ""

        if let raw = defaults.string(forKey: Keys.llmDownloadMirror),
           let parsed = LLMDownloadMirror(rawValue: raw) {
            self.llmDownloadMirror = parsed
        } else {
            self.llmDownloadMirror = .modelScope
        }

        let storedDebounce = defaults.integer(forKey: Keys.llmDebounceMs)
        self.llmDebounceMs = [150, 250, 400].contains(storedDebounce) ? storedDebounce : 250

        let storedMaxChars = defaults.integer(forKey: Keys.llmMaxChars)
        self.llmMaxChars = [8, 12, 20].contains(storedMaxChars) ? storedMaxChars : 12

        if let raw = defaults.string(forKey: Keys.llmAcceptKey),
           let parsed = LLMAcceptKey(rawValue: raw) {
            self.llmAcceptKey = parsed
        } else {
            self.llmAcceptKey = .tab
        }

        if defaults.object(forKey: Keys.llmIdleUnloadMinutes) == nil {
            self.llmIdleUnloadMinutes = 5
        } else {
            let storedIdle = defaults.integer(forKey: Keys.llmIdleUnloadMinutes)
            self.llmIdleUnloadMinutes = [0, 3, 5, 15].contains(storedIdle) ? storedIdle : 5
        }

        if let data = defaults.data(forKey: Keys.keyboardProfiles),
           var decoded = try? JSONDecoder().decode([String: KeyboardAssignmentProfile].self, from: data) {
            // Built-in Mac keyboards are locked to default input (.chinese) so users never lock themselves out
            var didSanitizeBuiltIn = false
            for (key, var profile) in decoded where Self.isBuiltInKeyboardProfile(profile) {
                if profile.role != .chinese {
                    profile.role = .chinese
                    decoded[key] = profile
                    didSanitizeBuiltIn = true
                }
            }
            self.keyboardProfiles = decoded
            if didSanitizeBuiltIn, let encoded = try? JSONEncoder().encode(decoded) {
                defaults.set(encoded, forKey: Keys.keyboardProfiles)
            }
        } else {
            self.keyboardProfiles = [:]
        }
    }

    /// Returns `true` if a persisted keyboard profile belongs to the Mac's built-in internal keyboard.
    static func isBuiltInKeyboardProfile(_ profile: KeyboardAssignmentProfile) -> Bool {
        let lower = profile.lastKnownName.lowercased()
        if lower.contains("internal keyboard") || lower.contains("apple internal") {
            return true
        }
        return profile.vendorID == 0 && profile.productID == 0
    }

    // MARK: - Per-Keyboard Assignment & Macro Helpers

    /// Resolves the saved profile for a physical keyboard, falling back to a unique (vendorID, productID)
    /// match if the keyboard was moved to another USB port (changing its locationID).
    func resolvedProfile(
        forDeviceID deviceID: String,
        vendorID: Int = 0,
        productID: Int = 0,
        connectedIDs: Set<String> = []
    ) -> KeyboardAssignmentProfile? {
        if let exact = keyboardProfiles[deviceID] {
            return exact
        }
        guard vendorID != 0 || productID != 0 else {
            return nil
        }
        let candidates = keyboardProfiles.values.filter { profile in
            profile.vendorID == vendorID
                && profile.productID == productID
                && !connectedIDs.contains(profile.id)
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    func keyboardRole(
        forDeviceID deviceID: String,
        vendorID: Int = 0,
        productID: Int = 0,
        connectedIDs: Set<String> = []
    ) -> KeyboardInputRole {
        if vendorID == 0 && productID == 0 {
            return .chinese
        }
        guard let profile = resolvedProfile(
            forDeviceID: deviceID,
            vendorID: vendorID,
            productID: productID,
            connectedIDs: connectedIDs
        ) else {
            return .chinese
        }
        if Self.isBuiltInKeyboardProfile(profile) {
            return .chinese
        }
        return profile.role
    }

    func keyboardRole(for device: KeyboardDeviceInfo, connectedIDs: Set<String> = []) -> KeyboardInputRole {
        // Built-in keyboard is permanently locked to default input and cannot be reassigned
        if device.isBuiltIn {
            return .chinese
        }
        return keyboardRole(
            forDeviceID: device.id,
            vendorID: device.vendorID,
            productID: device.productID,
            connectedIDs: connectedIDs
        )
    }

    func setKeyboardRole(_ role: KeyboardInputRole, for device: KeyboardDeviceInfo, connectedIDs: Set<String> = []) {
        // Disallow changing the built-in keyboard's role
        guard !device.isBuiltIn else {
            if var existing = keyboardProfiles[device.id], existing.role != .chinese {
                existing.role = .chinese
                keyboardProfiles[device.id] = existing
            }
            return
        }
        var profile: KeyboardAssignmentProfile
        if let exact = keyboardProfiles[device.id] {
            profile = exact
        } else if let fallback = resolvedProfile(
            forDeviceID: device.id,
            vendorID: device.vendorID,
            productID: device.productID,
            connectedIDs: connectedIDs
        ) {
            keyboardProfiles.removeValue(forKey: fallback.id)
            profile = fallback
            profile.id = device.id
        } else {
            profile = KeyboardAssignmentProfile(
                id: device.id,
                lastKnownName: device.displayName,
                vendorID: device.vendorID,
                productID: device.productID,
                role: role,
                macros: []
            )
        }
        profile.lastKnownName = device.displayName
        profile.vendorID = device.vendorID
        profile.productID = device.productID
        profile.role = role
        keyboardProfiles[device.id] = profile
    }

    func macros(
        forDeviceID deviceID: String,
        vendorID: Int = 0,
        productID: Int = 0,
        connectedIDs: Set<String> = []
    ) -> [KeyboardMacro] {
        resolvedProfile(
            forDeviceID: deviceID,
            vendorID: vendorID,
            productID: productID,
            connectedIDs: connectedIDs
        )?.macros ?? []
    }

    func addOrUpdateMacro(_ macro: KeyboardMacro, for device: KeyboardDeviceInfo, connectedIDs: Set<String> = []) {
        var profile: KeyboardAssignmentProfile
        if let exact = keyboardProfiles[device.id] {
            profile = exact
        } else if let fallback = resolvedProfile(
            forDeviceID: device.id,
            vendorID: device.vendorID,
            productID: device.productID,
            connectedIDs: connectedIDs
        ) {
            keyboardProfiles.removeValue(forKey: fallback.id)
            profile = fallback
            profile.id = device.id
        } else {
            profile = KeyboardAssignmentProfile(
                id: device.id,
                lastKnownName: device.displayName,
                vendorID: device.vendorID,
                productID: device.productID,
                role: .macro,
                macros: []
            )
        }
        profile.lastKnownName = device.displayName
        profile.vendorID = device.vendorID
        profile.productID = device.productID

        var normalized = macro
        normalized.outputText = KeyboardMacro.clampedInsertText(macro.outputText)

        if let idIndex = profile.macros.firstIndex(where: { $0.id == normalized.id }) {
            // Update the edited macro in place and remove any other entry bound to the same (scope, shortcut)
            profile.macros[idIndex] = normalized
            profile.macros.removeAll { other in
                other.id != normalized.id
                    && other.normalizedTargetBundleID == normalized.normalizedTargetBundleID
                    && other.keyCode == normalized.keyCode
                    && other.modifierRawValue == normalized.modifierRawValue
            }
        } else if let existingIdx = profile.macros.firstIndex(where: {
            $0.normalizedTargetBundleID == normalized.normalizedTargetBundleID
                && $0.keyCode == normalized.keyCode
                && $0.modifierRawValue == normalized.modifierRawValue
        }) {
            profile.macros[existingIdx].hidUsage = normalized.hidUsage
            profile.macros[existingIdx].keyDisplayName = normalized.keyDisplayName
            profile.macros[existingIdx].targetAppBundleID = normalized.targetAppBundleID
            profile.macros[existingIdx].targetAppName = normalized.targetAppName
            profile.macros[existingIdx].actionType = normalized.actionType
            profile.macros[existingIdx].outputText = normalized.outputText
            profile.macros[existingIdx].functionKeyID = normalized.functionKeyID
            profile.macros[existingIdx].customFunctionKeyCode = normalized.customFunctionKeyCode
            profile.macros[existingIdx].customFunctionModifierRawValue = normalized.customFunctionModifierRawValue
            profile.macros[existingIdx].customFunctionKeyDisplayName = normalized.customFunctionKeyDisplayName
            profile.macros[existingIdx].scriptCommand = normalized.scriptCommand
        } else {
            profile.macros.append(normalized)
        }
        keyboardProfiles[device.id] = profile
    }

    func deleteMacro(id macroID: UUID, for device: KeyboardDeviceInfo, connectedIDs: Set<String> = []) {
        guard var profile = resolvedProfile(
            forDeviceID: device.id,
            vendorID: device.vendorID,
            productID: device.productID,
            connectedIDs: connectedIDs
        ) else {
            return
        }
        if profile.id != device.id {
            keyboardProfiles.removeValue(forKey: profile.id)
            profile.id = device.id
        }
        profile.macros.removeAll { $0.id == macroID }
        keyboardProfiles[device.id] = profile
    }

    func deleteMacro(id macroID: UUID, forDeviceID deviceID: String) {
        guard var profile = keyboardProfiles[deviceID] else { return }
        profile.macros.removeAll { $0.id == macroID }
        keyboardProfiles[deviceID] = profile
    }

    func removeKeyboardProfile(forDeviceID deviceID: String) {
        keyboardProfiles.removeValue(forKey: deviceID)
    }

    func matchingMacro(
        forDeviceID deviceID: String,
        vendorID: Int = 0,
        productID: Int = 0,
        connectedIDs: Set<String> = [],
        keyCode: UInt16,
        hidUsage: UInt32?,
        modifiers: NSEvent.ModifierFlags,
        activeAppBundleID: String? = nil
    ) -> KeyboardMacro? {
        let profileMacros = macros(
            forDeviceID: deviceID,
            vendorID: vendorID,
            productID: productID,
            connectedIDs: connectedIDs
        )
        guard !profileMacros.isEmpty else { return nil }
        let modRaw = HIDKeyMapping.normalizedModifierRawValue(modifiers)
        let keyMatches = profileMacros.filter { macro in
            guard macro.modifierRawValue == modRaw else { return false }
            if macro.keyCode == keyCode {
                return true
            }
            if let hidUsage, hidUsage != 0, macro.hidUsage == hidUsage {
                return true
            }
            return false
        }
        guard !keyMatches.isEmpty else { return nil }

        let resolvedAppID = (activeAppBundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        // Prefer app-specific macro matching the active frontmost application first
        if let resolvedAppID, !resolvedAppID.isEmpty,
           let appSpecific = keyMatches.first(where: { $0.normalizedTargetBundleID == resolvedAppID }) {
            return appSpecific
        }

        // Fall back to global macro (targetAppBundleID == nil)
        return keyMatches.first(where: { $0.isGlobalScope })
    }

    var hasAnySpecialKeyboardAssignment: Bool {
        keyboardProfiles.values.contains {
            !Self.isBuiltInKeyboardProfile($0) && ($0.role == .english || $0.role == .macro || $0.role == .morse)
        }
    }

    var hasAnyMacroKeyboardRule: Bool {
        keyboardProfiles.values.contains {
            !Self.isBuiltInKeyboardProfile($0) && $0.role == .macro && !$0.macros.isEmpty
        }
    }

    var hasAnyMacroKeyboard: Bool {
        keyboardProfiles.values.contains {
            !Self.isBuiltInKeyboardProfile($0) && $0.role == .macro
        }
    }

    var hasAnyMorseKeyboard: Bool {
        keyboardProfiles.values.contains {
            !Self.isBuiltInKeyboardProfile($0) && $0.role == .morse
        }
    }

    func morseConfig(
        forDeviceID deviceID: String,
        vendorID: Int = 0,
        productID: Int = 0,
        connectedIDs: Set<String> = []
    ) -> MorseKeyboardConfig {
        resolvedProfile(
            forDeviceID: deviceID,
            vendorID: vendorID,
            productID: productID,
            connectedIDs: connectedIDs
        )?.morseConfig ?? MorseKeyboardConfig()
    }

    func morseConfig(for device: KeyboardDeviceInfo, connectedIDs: Set<String> = []) -> MorseKeyboardConfig {
        morseConfig(
            forDeviceID: device.id,
            vendorID: device.vendorID,
            productID: device.productID,
            connectedIDs: connectedIDs
        )
    }

    func updateMorseConfig(
        for device: KeyboardDeviceInfo,
        connectedIDs: Set<String> = [],
        mutate: (inout MorseKeyboardConfig) -> Void
    ) {
        var profile: KeyboardAssignmentProfile
        if let exact = keyboardProfiles[device.id] {
            profile = exact
        } else if let fallback = resolvedProfile(
            forDeviceID: device.id,
            vendorID: device.vendorID,
            productID: device.productID,
            connectedIDs: connectedIDs
        ) {
            keyboardProfiles.removeValue(forKey: fallback.id)
            profile = fallback
            profile.id = device.id
        } else {
            profile = KeyboardAssignmentProfile(
                id: device.id,
                lastKnownName: device.displayName,
                vendorID: device.vendorID,
                productID: device.productID,
                role: .morse,
                macros: [],
                morseConfig: MorseKeyboardConfig()
            )
        }
        profile.lastKnownName = device.displayName
        profile.vendorID = device.vendorID
        profile.productID = device.productID
        mutate(&profile.morseConfig)
        profile.morseConfig.sidetoneFrequencyHz = min(2000, max(300, profile.morseConfig.sidetoneFrequencyHz))
        profile.morseConfig.speedWPM = min(30, max(5, profile.morseConfig.speedWPM))
        keyboardProfiles[device.id] = profile
    }
}

/// Manages macOS global `TISRomanSwitchState` ("Use Caps Lock key to switch to and from ABC")
/// using documented CoreFoundation Preferences APIs so Caps Lock stays inside Volley 速录.
enum SystemCapsLockSwitchManager {
    private static let key = "TISRomanSwitchState" as CFString

    static var isSystemCapsLockSwitchEnabled: Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        guard let raw = CFPreferencesCopyValue(
            key,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else {
            return false
        }
        if let num = raw as? NSNumber {
            return num.intValue != 0
        }
        return false
    }

    @discardableResult
    static func setSystemCapsLockSwitch(enabled: Bool) -> Bool {
        let num = NSNumber(value: enabled ? 1 : 0)
        CFPreferencesSetValue(
            key,
            num,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let synced = CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let center = DistributedNotificationCenter.default()
        center.postNotificationName(
            NSNotification.Name("AppleEnabledInputSourcesChangedNotification"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        center.postNotificationName(
            NSNotification.Name("com.apple.Carbon.TISNotifyEnabledKeyboardInputSourcesChanged"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        return synced
    }

    static func disableIfConfigured() {
        guard VolleySettings.shared.autoDisableSystemCapsLockSwitch else { return }
        if isSystemCapsLockSwitchEnabled {
            setSystemCapsLockSwitch(enabled: false)
        }
    }
}

/// Manages macOS `com.apple.HIToolbox` -> `AppleGlobalTextInputProperties` ->
/// `TextInputGlobalPropertyPerContextInput` ("Automatically switch to a document's input source").
/// When disabled (`0`), selecting Volley 速录 is inherited across all windows and newly launched apps.
enum SystemPerDocumentInputManager {
    private static let domain = "com.apple.HIToolbox" as CFString
    private static let dictKey = "AppleGlobalTextInputProperties" as CFString
    private static let perContextKey = "TextInputGlobalPropertyPerContextInput"

    static var isPerDocumentInputEnabled: Bool {
        CFPreferencesAppSynchronize(domain)
        guard let raw = CFPreferencesCopyValue(
            dictKey,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? [String: Any],
              let val = raw[perContextKey] as? NSNumber else {
            return false
        }
        return val.intValue != 0
    }

    @discardableResult
    static func setPerDocumentInput(enabled: Bool) -> Bool {
        CFPreferencesAppSynchronize(domain)
        var props = (CFPreferencesCopyValue(
            dictKey,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? [String: Any]) ?? [:]
        props[perContextKey] = NSNumber(value: enabled ? 1 : 0)

        CFPreferencesSetValue(
            dictKey,
            props as CFDictionary,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        let synced = CFPreferencesSynchronize(
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )

        let center = DistributedNotificationCenter.default()
        center.postNotificationName(
            NSNotification.Name("AppleEnabledInputSourcesChangedNotification"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        center.postNotificationName(
            NSNotification.Name("com.apple.Carbon.TISNotifyEnabledKeyboardInputSourcesChanged"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        return synced
    }

    static func disablePerDocumentSwitchIfConfigured() {
        guard VolleySettings.shared.inheritInputSourceAcrossWindows else { return }
        if isPerDocumentInputEnabled {
            setPerDocumentInput(enabled: false)
        }
    }
}

/// Keeps Volley 速录 as the default input source whenever the user launches a new app
/// or switches windows/apps (even when macOS tries to reset newly opened apps to ABC).
/// Uses documented `NSWorkspace` notifications + Carbon `TISSelectInputSource` and strictly
/// respects macOS Secure Input mode (password fields) and explicit switches to other IMEs.
final class DefaultInputSourceKeeper {
    static let shared = DefaultInputSourceKeeper()

    static let volleyBundleID = "cn.netkiller.inputmethod.volley"
    static let volleyModeID = "cn.netkiller.inputmethod.volley.shuangpin"

    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "DefaultIME")

    private static let excludedBundleIDs: Set<String> = [
        "cn.netkiller.inputmethod.volley",
        "com.apple.loginwindow",
        "com.apple.SecurityAgent",
        "com.apple.ScreenSaver.Engine",
    ]

    private var isStarted = false
    private var userManuallySwitchedToOtherIME = false
    private var lastAppTransitionTime: CFAbsoluteTime = 0
    private var lastActivatedPID: pid_t = 0
    private var recentlyLaunchedPIDs: [pid_t: CFAbsoluteTime] = [:]
    private var restoreAttemptsForCurrentActivation = 0
    private var accidentalRestoreWindowStart: CFAbsoluteTime = 0
    private var accidentalRestoreCountInWindow = 0
    private var lastSelfSelectTime: CFAbsoluteTime = 0
    private var pendingChecks: [DispatchWorkItem] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var tisObserver: NSObjectProtocol?

    private init() {}

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let wsCenter = NSWorkspace.shared.notificationCenter

        let launchObs = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self.handleApplicationLaunched(app)
        }

        let activateObs = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self.handleApplicationActivated(app)
        }

        let sessionObs = wsCenter.addObserver(
            forName: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.handleSessionBecameActive()
        }

        workspaceObservers = [launchObs, activateObs, sessionObs]

        tisObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleInputSourceChanged()
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        cancelPendingChecks()
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        if let tisObserver {
            DistributedNotificationCenter.default().removeObserver(tisObserver)
            self.tisObserver = nil
        }
    }

    func noteVolleyActivated() {
        userManuallySwitchedToOtherIME = false
    }

    func setVolleyAsDefaultNow() {
        userManuallySwitchedToOtherIME = false
        SystemPerDocumentInputManager.setPerDocumentInput(enabled: false)
        _ = selectVolleyInputSource()
    }

    private func handleApplicationLaunched(_ app: NSRunningApplication) {
        if let bid = app.bundleIdentifier, Self.excludedBundleIDs.contains(bid) {
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        pruneLaunchedPIDs(now: now)
        recentlyLaunchedPIDs[app.processIdentifier] = now

        guard VolleySettings.shared.inheritInputSourceAcrossWindows,
              !userManuallySwitchedToOtherIME else {
            return
        }

        if app.isActive {
            beginRestoreWindow(for: app, isNewlyLaunched: true)
        }
    }

    private func handleApplicationActivated(_ app: NSRunningApplication) {
        if let bid = app.bundleIdentifier, Self.excludedBundleIDs.contains(bid) {
            cancelPendingChecks()
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        pruneLaunchedPIDs(now: now)
        let isNewlyLaunched = recentlyLaunchedPIDs[app.processIdentifier].map { (now - $0) < 12.0 } ?? false

        guard VolleySettings.shared.inheritInputSourceAcrossWindows,
              !userManuallySwitchedToOtherIME else {
            return
        }

        beginRestoreWindow(for: app, isNewlyLaunched: isNewlyLaunched)
    }

    private func handleSessionBecameActive() {
        guard VolleySettings.shared.inheritInputSourceAcrossWindows,
              !userManuallySwitchedToOtherIME else {
            return
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            beginRestoreWindow(for: front, isNewlyLaunched: false)
        }
    }

    private func handleInputSourceChanged() {
        guard let currentID = Self.currentInputSourceID() else { return }

        if Self.isVolleyInputSourceID(currentID) {
            userManuallySwitchedToOtherIME = false
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        // Ignore notifications caused immediately by our own TISSelectInputSource call
        if now - lastSelfSelectTime < 0.35 {
            return
        }

        // Never fight macOS Secure Input (password fields, sudo prompts, etc.)
        if IsSecureEventInputEnabled() {
            return
        }

        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let inAppTransitionWindow = (now - lastAppTransitionTime) <= 2.2
        let isRecentlyLaunchedFrontApp = recentlyLaunchedPIDs[frontPID].map { (now - $0) < 6.0 } ?? false

        if inAppTransitionWindow || isRecentlyLaunchedFrontApp {
            // macOS automatically switched a newly launched/activated app to ABC -> restore Volley
            guard VolleySettings.shared.inheritInputSourceAcrossWindows,
                  !userManuallySwitchedToOtherIME,
                  restoreAttemptsForCurrentActivation < 3 else {
                return
            }
            let targetPID = frontPID
            let work = DispatchWorkItem { [weak self] in
                self?.ensureVolleyIfNeeded(expectedFrontPID: targetPID, reason: "tis-auto-revert")
            }
            pendingChecks.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
            return
        }

        // Outside of an app launch/switch:
        // 1. If user explicitly picked another non-ASCII IME (e.g. Apple Shuangpin), pause auto-switching
        //    until they switch back to Volley.
        if !Self.isSystemASCIIKeyboardLayoutID(currentID) {
            userManuallySwitchedToOtherIME = true
            return
        }

        // 2. If macOS jumped to ABC while the user was actively typing (e.g. accidental Fn/Globe or
        //    Ctrl+Space), immediately restore Volley — while still respecting deliberate mouse clicks
        //    on ABC in the menu bar when no key was just pressed.
        let recentTypingKey = (now - MacroExecutionManager.shared.lastKeyboardActivityTime) <= 1.2
        if VolleySettings.shared.preventAccidentalABCSwitch,
           !userManuallySwitchedToOtherIME,
           recentTypingKey {
            if now - accidentalRestoreWindowStart > 3.0 {
                accidentalRestoreWindowStart = now
                accidentalRestoreCountInWindow = 0
            }
            guard accidentalRestoreCountInWindow < 3 else { return }
            accidentalRestoreCountInWindow += 1
            let work = DispatchWorkItem { [weak self] in
                guard let self,
                      VolleySettings.shared.preventAccidentalABCSwitch,
                      !self.userManuallySwitchedToOtherIME,
                      !IsSecureEventInputEnabled(),
                      let cur = Self.currentInputSourceID(),
                      Self.isSystemASCIIKeyboardLayoutID(cur) else {
                    return
                }
                if self.selectVolleyInputSource() {
                    Self.logger.info("Restored Volley after accidental keyboard switch to \(cur, privacy: .public)")
                }
            }
            pendingChecks.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
        }
    }

    private func beginRestoreWindow(for app: NSRunningApplication, isNewlyLaunched: Bool) {
        cancelPendingChecks()
        lastAppTransitionTime = CFAbsoluteTimeGetCurrent()
        lastActivatedPID = app.processIdentifier
        restoreAttemptsForCurrentActivation = 0

        let targetPID = app.processIdentifier
        // Check quickly after activation, and again after UI/text-view initialization for newly launched apps
        let delays: [TimeInterval] = isNewlyLaunched ? [0.06, 0.35, 1.0, 2.0] : [0.06, 0.35]
        for delay in delays {
            let work = DispatchWorkItem { [weak self] in
                self?.ensureVolleyIfNeeded(
                    expectedFrontPID: targetPID,
                    reason: isNewlyLaunched ? "app-launch" : "app-activate"
                )
            }
            pendingChecks.append(work)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func ensureVolleyIfNeeded(expectedFrontPID: pid_t, reason: String) {
        guard VolleySettings.shared.inheritInputSourceAcrossWindows,
              !userManuallySwitchedToOtherIME,
              !IsSecureEventInputEnabled(),
              restoreAttemptsForCurrentActivation < 3 else {
            return
        }

        if expectedFrontPID != 0,
           let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != expectedFrontPID {
            return
        }

        guard let currentID = Self.currentInputSourceID() else { return }
        if Self.isVolleyInputSourceID(currentID) {
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        if now - lastSelfSelectTime < 0.15 {
            return
        }

        restoreAttemptsForCurrentActivation += 1
        if selectVolleyInputSource() {
            Self.logger.info("Restored Volley as default input source (\(reason), previous=\(currentID, privacy: .public))")
        }
    }

    @discardableResult
    func selectVolleyInputSource() -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }

        let filter = [kTISPropertyInputSourceID as String: Self.volleyModeID] as CFDictionary
        var targetSource: TISInputSource?
        if let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
           let first = list.first {
            targetSource = first
        } else if let allList = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
                  let first = allList.first {
            TISEnableInputSource(first)
            targetSource = first
        }

        guard let source = targetSource else {
            return false
        }

        lastSelfSelectTime = CFAbsoluteTimeGetCurrent()
        let status = TISSelectInputSource(source)
        return status == noErr
    }

    private func cancelPendingChecks() {
        for item in pendingChecks {
            item.cancel()
        }
        pendingChecks.removeAll()
    }

    private func pruneLaunchedPIDs(now: CFAbsoluteTime) {
        recentlyLaunchedPIDs = recentlyLaunchedPIDs.filter { now - $0.value < 20.0 }
    }

    static func currentInputSourceID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    static func isVolleyInputSourceID(_ id: String) -> Bool {
        id == volleyModeID || id == volleyBundleID
    }

    static func isSystemASCIIKeyboardLayoutID(_ id: String) -> Bool {
        id.hasPrefix("com.apple.keylayout.")
    }
}
