//
//  ShuangpinScheme.swift
//  volley
//
//  Complete definitions for all mainstream Chinese Shuangpin (双拼) keyboard layouts,
//  driving both the live typing decoder and the Preferences keyboard chart.
//

import Foundation

public nonisolated enum ZeroInitialMode: Equatable, Sendable {
    /// Fixed leading key for all zero-initial syllables (e.g. `o` in Microsoft/Sogou/ABC/Ziguang, `a` in GB).
    case fixedKey(Character)
    /// Xiaohe style: 1-letter repeats (`aa/ee/oo`), 2-letter spells directly (`ai/an/ao/ei/en/er/ou`),
    /// 3-letter uses first letter + final key (`ang -> ah`, `eng -> eg`).
    case selfLeading
    /// Supports BOTH a fixed leading key (e.g. `o`) and self-leading spelling (Ziranma, Pinyin++).
    case both(Character)
}

public nonisolated struct ShuangpinKeyCap: Equatable, Identifiable, Sendable {
    public let id: String
    public let keyLabel: String
    /// Special initial label shown in accent color (e.g. "zh", "ch", "sh", "零"), or empty if regular/none.
    public let initialBadge: String
    /// Finals mapped to this key for display (e.g. "iang uang", "ing", "ui ü").
    public let finalsDisplay: String
}

public nonisolated enum ShuangpinScheme: String, CaseIterable, Identifiable, Sendable {
    case microsoft
    case xiaohe
    case ziranma
    case sogou
    case abc
    case ziguang
    case pinyinjj
    case gb

    public var id: String { rawValue }

    /// Name displayed in the Preferences layout dropdown.
    public var displayName: String {
        switch self {
        case .microsoft: return "微软拼音"
        case .xiaohe: return "小鹤双拼"
        case .ziranma: return "自然码"
        case .sogou: return "搜狗双拼"
        case .abc: return "智能ABC"
        case .ziguang: return "紫光双拼"
        case .pinyinjj: return "拼音加加"
        case .gb: return "国标双拼"
        }
    }

    /// Heading displayed below the dropdown (pure Chinese, no English suffix).
    public var chartTitle: String {
        switch self {
        case .microsoft: return "微软双拼键位速查"
        case .xiaohe: return "小鹤双拼键位速查"
        case .ziranma: return "自然码键位速查"
        case .sogou: return "搜狗双拼键位速查"
        case .abc: return "智能ABC键位速查"
        case .ziguang: return "紫光双拼键位速查"
        case .pinyinjj: return "拼音加加键位速查"
        case .gb: return "国标双拼键位速查"
        }
    }

    /// Special multi-letter initial mappings (`zh`, `ch`, `sh`).
    public var specialInitials: [Character: String] {
        switch self {
        case .microsoft, .xiaohe, .ziranma, .sogou, .gb:
            return ["v": "zh", "i": "ch", "u": "sh"]
        case .abc:
            return ["a": "zh", "e": "ch", "v": "sh"]
        case .ziguang:
            return ["u": "zh", "a": "ch", "i": "sh"]
        case .pinyinjj:
            return ["v": "zh", "u": "ch", "i": "sh"]
        }
    }

    /// Zero-initial rule for this scheme.
    public var zeroInitialMode: ZeroInitialMode {
        switch self {
        case .microsoft, .sogou, .abc, .ziguang:
            return .fixedKey("o")
        case .xiaohe:
            return .selfLeading
        case .ziranma, .pinyinjj:
            return .both("o")
        case .gb:
            return .fixedKey("a")
        }
    }

    /// Whether `;` (semicolon) is used as a final key (`ing`) in this scheme.
    public var usesSemicolonFinal: Bool {
        switch self {
        case .microsoft, .sogou, .ziguang:
            return true
        case .xiaohe, .ziranma, .abc, .pinyinjj, .gb:
            return false
        }
    }

    /// Ordered final candidates per key (`uo` before `o` so `lo` prioritizes `luo`).
    public var finalMap: [Character: [String]] {
        switch self {
        case .microsoft:
            return [
                "q": ["iu"], "w": ["ia", "ua"], "e": ["e"], "r": ["uan", "er"],
                "t": ["ue", "ve"], "y": ["uai", "v"], "u": ["u"], "i": ["i"],
                "o": ["uo", "o"], "p": ["un"],
                "a": ["a"], "s": ["ong", "iong"], "d": ["iang", "uang"], "f": ["en"],
                "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ao"],
                "l": ["ai"], ";": ["ing"],
                "z": ["ei"], "x": ["ie"], "c": ["iao"], "v": ["ui", "v", "ve"],
                "b": ["ou"], "n": ["in"], "m": ["ian"]
            ]

        case .xiaohe:
            return [
                "q": ["iu"], "w": ["ei"], "e": ["e"], "r": ["uan"],
                "t": ["ue", "ve"], "y": ["un"], "u": ["u"], "i": ["i"],
                "o": ["uo", "o"], "p": ["ie"],
                "a": ["a"], "s": ["ong", "iong"], "d": ["ai"], "f": ["en"],
                "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ing", "uai"],
                "l": ["iang", "uang"],
                "z": ["ou"], "x": ["ia", "ua"], "c": ["ao"], "v": ["ui", "v"],
                "b": ["in"], "n": ["iao"], "m": ["ian"]
            ]

        case .ziranma:
            return [
                "q": ["iu"], "w": ["ia", "ua"], "e": ["e"], "r": ["uan", "er"],
                "t": ["ue", "ve"], "y": ["ing", "uai"], "u": ["u"], "i": ["i"],
                "o": ["uo", "o"], "p": ["un"],
                "a": ["a"], "s": ["ong", "iong"], "d": ["iang", "uang"], "f": ["en"],
                "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ao"],
                "l": ["ai"],
                "z": ["ei"], "x": ["ie"], "c": ["iao"], "v": ["ui", "v"],
                "b": ["ou"], "n": ["in"], "m": ["ian"]
            ]

        case .sogou:
            return [
                "q": ["iu"], "w": ["ia", "ua"], "e": ["e"], "r": ["uan", "er"],
                "t": ["ue", "ve"], "y": ["uai"], "u": ["u"], "i": ["i"],
                "o": ["uo", "o"], "p": ["un"],
                "a": ["a"], "s": ["ong", "iong"], "d": ["iang", "uang"], "f": ["en"],
                "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ao"],
                "l": ["ai"], ";": ["ing"],
                "z": ["ei"], "x": ["ie"], "c": ["iao"], "v": ["ui", "v"],
                "b": ["ou"], "n": ["in"], "m": ["ian"]
            ]

        case .abc:
            return [
                "q": ["ei"], "w": ["ian"], "e": ["e"], "r": ["iu", "er"],
                "t": ["iang", "uang"], "y": ["ing"], "u": ["u"], "i": ["i"],
                "o": ["uo", "o"], "p": ["uan"],
                "a": ["a"], "s": ["ong", "iong"], "d": ["ia", "ua"], "f": ["en"],
                "g": ["eng"], "h": ["ang"], "j": ["an"], "k": ["ao"],
                "l": ["ai"],
                "z": ["iao"], "x": ["ie"], "c": ["in", "uai"], "v": ["v"],
                "b": ["ou"], "n": ["un"], "m": ["ui", "ue", "ve"]
            ]

        case .ziguang:
            return [
                "q": ["ao"], "w": ["en"], "e": ["e"], "r": ["an"],
                "t": ["eng"], "y": ["in", "uai"], "u": ["u"], "i": ["i"],
                "o": ["uo", "o"], "p": ["ai"],
                "a": ["a"], "s": ["ang"], "d": ["ie"], "f": ["ian"],
                "g": ["iang", "uang"], "h": ["ong", "iong"], "j": ["iu", "er"], "k": ["ei"],
                "l": ["uan"], ";": ["ing"],
                "z": ["ou"], "x": ["ia", "ua"], "c": [], "v": ["v"],
                "b": ["iao"], "n": ["ui", "ue", "ve"], "m": ["un"]
            ]

        case .pinyinjj:
            return [
                "q": ["ing", "er"], "w": ["ei"], "e": ["e"], "r": ["en"],
                "t": ["eng"], "y": ["ong", "iong"], "u": ["u"], "i": ["i"],
                "o": ["uo", "o"], "p": ["ou"],
                "a": ["a"], "s": ["ai"], "d": ["ao"], "f": ["an"],
                "g": ["ang"], "h": ["iang", "uang"], "j": ["ian"], "k": ["iao"],
                "l": ["in"],
                "z": ["un"], "x": ["ue", "ve", "uai"], "c": ["uan"], "v": ["ui", "v"],
                "b": ["ia", "ua"], "n": ["iu"], "m": ["ie"]
            ]

        case .gb:
            return [
                "q": ["ia", "ua"], "w": ["uan"], "e": ["e"], "r": ["en"],
                "t": ["ie"], "y": ["iu", "uai"], "u": ["u"], "i": ["i"],
                "o": ["uo", "o"], "p": ["ou"],
                "a": ["a"], "s": ["ong", "iong"], "d": ["ian"], "f": ["an"],
                "g": ["ang"], "h": ["eng"], "j": ["ing"], "k": ["ai"],
                "l": ["in", "er"],
                "z": ["un"], "x": ["ue", "ve"], "c": ["ao"], "v": ["ui", "v"],
                "b": ["ei"], "n": ["iang", "uang"], "m": ["iao"]
            ]
        }
    }

    /// Scheme-specific reminders displayed below the keyboard chart.
    public var notes: [String] {
        switch self {
        case .microsoft:
            return [
                "翘舌声母：zh = V，ch = I，sh = U",
                "零声母规则：统一用 O 引导（如：啊=oa、爱=ol、安=oj、恩=of、二=or、昂=oh）",
                "特别提醒：分号键 ; 跟在 b/p/m/d/t/n/l/j/q/x/y 后代表韵母 ing（如：北京=bzj;），其余情况输出中文分号 ；"
            ]
        case .xiaohe:
            return [
                "翘舌声母：zh = V，ch = I，sh = U",
                "零声母规则：单字母双写（啊=aa、鹅=ee、哦=oo），双字母直拼（爱=ai、安=an、二=er），三字母首字母+韵母键（昂=ah、鞥=eg）",
                "特别提醒：不占用分号键 ;，韵母 ing 与 uai 共用 K 键（如：北京=bwjk）"
            ]
        case .ziranma:
            return [
                "翘舌声母：zh = V，ch = I，sh = U",
                "零声母规则：支持直拼（啊=aa、爱=ai、安=an、昂=ah），同时兼容 O 引导（如：啊=oa、爱=ol、安=oj）",
                "特别提醒：不占用分号键 ;，韵母 ing 与 uai 共用 Y 键（如：北京=bzjy）"
            ]
        case .sogou:
            return [
                "翘舌声母：zh = V，ch = I，sh = U",
                "零声母规则：统一用 O 引导（如：啊=oa、爱=ol、安=oj、恩=of、二=or、昂=oh）",
                "特别提醒：沿用分号键 ; 表示 ing（如：北京=bzj;）；ü 位于 V 键（女=nv、绿=lv），üe 位于 T 键（略=lt、虐=nt）"
            ]
        case .abc:
            return [
                "翘舌声母：zh = A，ch = E，sh = V（注意与微软/小鹤不同）",
                "零声母规则：统一用 O 引导（如：啊=oa、爱=ol、安=oj、恩=of、二=or、昂=oh）",
                "特别提醒：不占用分号键 ;，韵母 ing 在 Y 键；ui/ue/üe 共用 M 键，in/uai 共用 C 键"
            ]
        case .ziguang:
            return [
                "翘舌声母：zh = U，ch = A，sh = I（注意与微软/小鹤不同）",
                "零声母规则：统一用 O 引导（如：啊=oa、爱=op、安=or、昂=os、熬=oq、恩=ow）",
                "特别提醒：使用分号键 ; 表示 ing（如：北京=bkj;），C 键不承载韵母，仅作声母 c"
            ]
        case .pinyinjj:
            return [
                "翘舌声母：zh = V，ch = U，sh = I（注意 ch/sh 与微软/小鹤互换）",
                "零声母规则：支持直拼（啊=aa、爱=ai、安=an、昂=ag），同时兼容 O 引导（如：啊=oa、爱=os、安=of）",
                "特别提醒：不占用分号键 ;，韵母 ing 与 er 共用 Q 键（如：北京=bwjq）"
            ]
        case .gb:
            return [
                "翘舌声母：zh = V，ch = I，sh = U",
                "零声母规则：特别注意！国标双拼统一用 A 引导（如：啊=aa、鹅=ae、哦=ao、爱=ak、安=af、昂=ag、二=al）",
                "特别提醒：不占用分号键 ;，韵母 ing 在 J 键（如：北京=bbjj），in 与 er 共用 L 键"
            ]
        }
    }

    /// Generates the 3-row QWERTY keyboard visual layout directly from the active scheme definition.
    public var keyboardRows: [[ShuangpinKeyCap]] {
        let row1: [Character] = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"]
        let row2: [Character] = usesSemicolonFinal
            ? ["a", "s", "d", "f", "g", "h", "j", "k", "l", ";"]
            : ["a", "s", "d", "f", "g", "h", "j", "k", "l"]
        let row3: [Character] = ["z", "x", "c", "v", "b", "n", "m"]

        return [row1, row2, row3].map { row in
            row.map { key in
                let badge = initialBadge(for: key)
                let finals = finalsDisplay(for: key)
                return ShuangpinKeyCap(
                    id: "\(rawValue)-\(key)",
                    keyLabel: String(key).uppercased(),
                    initialBadge: badge,
                    finalsDisplay: finals
                )
            }
        }
    }

    private func initialBadge(for key: Character) -> String {
        if let special = specialInitials[key] {
            return special
        }
        switch zeroInitialMode {
        case .fixedKey(let z) where z == key:
            return "零"
        case .both(let z) where z == key:
            return "零"
        default:
            return ""
        }
    }

    private func finalsDisplay(for key: Character) -> String {
        guard let finals = finalMap[key], !finals.isEmpty else {
            return ""
        }
        // Format `v` as `ü` and `ve` as `üe` for human-friendly display, avoiding duplicate `ue üe` noise
        var displayTokens: [String] = []
        for f in finals {
            let formatted: String
            switch f {
            case "v": formatted = "ü"
            case "ve": formatted = "üe"
            default: formatted = f
            }
            if !displayTokens.contains(formatted) {
                displayTokens.append(formatted)
            }
        }
        return displayTokens.joined(separator: " ")
    }
}
