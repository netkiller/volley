//
//  PinyinKeyboardLayout.swift
//  volley
//
//  Input mode (双拼 / 拼音) and physical keyboard layouts (QWERTY, Dvorak, Colemak-DH)
//  for both Quanpin typing remapping and live visual keyboard / NKRO testing.
//

import Foundation

public nonisolated enum VolleyInputMode: String, CaseIterable, Identifiable, Sendable {
    case shuangpin
    case quanpin

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .shuangpin: return "双拼"
        case .quanpin: return "拼音"
        }
    }
}

public nonisolated struct PinyinKeyCap: Equatable, Identifiable, Sendable {
    public let id: String
    /// Physical macOS ANSI virtual keyCode for 1:1 hardware key lighting & remapping.
    public let keyCode: UInt16
    /// Label rendered on this keycap (e.g. "Q", "A", ";", "'", ",", ".", "/").
    public let keyLabel: String
    /// Lowercase character emitted when this physical key is pressed in this layout.
    public let character: Character
    /// Whether this key is one of the 8 home-row resting keys (subtle visual cue).
    public let isHomeKey: Bool
}

public nonisolated enum PinyinKeyboardLayout: String, CaseIterable, Identifiable, Sendable {
    case qwerty
    case dvorak
    case colemakDH

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .qwerty: return "QWERTY"
        case .dvorak: return "Dvorak"
        case .colemakDH: return "Colemak-DH"
        }
    }

    public var chartTitle: String {
        switch self {
        case .qwerty: return "QWERTY 键盘布局"
        case .dvorak: return "Dvorak 键盘布局"
        case .colemakDH: return "Colemak-DH 键盘布局"
        }
    }

    public var notes: [String] {
        switch self {
        case .qwerty:
            return [
                "标准通用美式 QWERTY 键盘配列，全拼模式下直接按字母键拼写完整拼音（支持 v 代替 ü，支持 ' 分隔音节如 xi'an）。",
                "内置 47 万词库与智能词频记忆，输入首字母或部分拼音即可实时联想候选词。"
            ]
        case .dvorak:
            return [
                "Dvorak 简化键盘布局：全部元音（A O E U I）集中在左手基准行，高频辅音（D H T N S）集中在右手基准行，左右手交替率高。",
                "在系统保持美式英文键盘时，Volley 拼音模式会自动将物理按键映射为 Dvorak 字母，无需额外切换系统键盘布局。"
            ]
        case .colemakDH:
            return [
                "Colemak-DH 人体工学布局：在 Colemak 基础上将高频键 D、H 移至更舒适的下行位置，大幅减少食指横向伸展。",
                "保留左下角 Z X C 区域，兼顾快捷键习惯与高效拼音录入；Volley 会自动按物理键位映射为 Colemak-DH 字母。"
            ]
        }
    }

    /// Physical ANSI virtual keyCodes for the 3 main 10-key rows.
    private static let rowKeyCodes: [[UInt16]] = [
        [12, 13, 14, 15, 17, 16, 32, 34, 31, 35], // Q W E R T Y U I O P
        [0, 1, 2, 3, 5, 4, 38, 40, 37, 41],       // A S D F G H J K L ;
        [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]      // Z X C V B N M , . /
    ]

    private var rowCharacters: [[Character]] {
        switch self {
        case .qwerty:
            return [
                ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
                ["a", "s", "d", "f", "g", "h", "j", "k", "l", ";"],
                ["z", "x", "c", "v", "b", "n", "m", ",", ".", "/"]
            ]
        case .dvorak:
            return [
                ["'", ",", ".", "p", "y", "f", "g", "c", "r", "l"],
                ["a", "o", "e", "u", "i", "d", "h", "t", "n", "s"],
                [";", "q", "j", "k", "x", "b", "m", "w", "v", "z"]
            ]
        case .colemakDH:
            return [
                ["q", "w", "f", "p", "b", "j", "l", "u", "y", ";"],
                ["a", "r", "s", "t", "g", "m", "n", "e", "i", "o"],
                ["z", "x", "c", "d", "v", "k", "h", ",", ".", "/"]
            ]
        }
    }

    /// 3-row visual keyboard grid matching physical ANSI key positions.
    public var keyboardRows: [[PinyinKeyCap]] {
        let codes = Self.rowKeyCodes
        let chars = rowCharacters
        return (0..<3).map { rowIdx in
            (0..<10).map { colIdx in
                let ch = chars[rowIdx][colIdx]
                let code = codes[rowIdx][colIdx]
                let isHome = (rowIdx == 1) && (colIdx <= 3 || colIdx >= 6)
                return PinyinKeyCap(
                    id: "\(rawValue)-\(code)",
                    keyCode: code,
                    keyLabel: String(ch).uppercased(),
                    character: ch,
                    isHomeKey: isHome
                )
            }
        }
    }

    /// Maps a physical ANSI macOS virtual keyCode to the lowercase character in this layout.
    public func character(forKeyCode keyCode: UInt16) -> Character? {
        let codes = Self.rowKeyCodes
        let chars = rowCharacters
        for r in 0..<3 {
            for c in 0..<10 {
                if codes[r][c] == keyCode {
                    return chars[r][c]
                }
            }
        }
        return nil
    }
}
