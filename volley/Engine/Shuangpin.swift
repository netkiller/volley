//
//  Shuangpin.swift
//  volley
//
//  Multi-scheme Shuangpin (双拼) parser and syllable decoder supporting both
//  sequential input and simultaneous chorded (并击) input across all 8 layouts.
//

import Foundation

public nonisolated struct InputToken: Equatable, Sendable {
    /// Raw keys for this token: 1 character for a sequential key, or 2 characters for a simultaneous chord.
    public let rawKeys: String
    /// Whether this token was produced by a simultaneous 2-key chord (并击).
    public let isChord: Bool
    /// When true (very small inter-key delta <= 35ms), both chord orders compete purely by frequency/context.
    public let prioritizeByFrequency: Bool

    public init(rawKeys: String, isChord: Bool = false, prioritizeByFrequency: Bool = false) {
        self.rawKeys = rawKeys.lowercased()
        self.isChord = isChord
        self.prioritizeByFrequency = prioritizeByFrequency
    }
}

public nonisolated struct ShuangpinSyllable: Equatable, Sendable {
    /// Raw keys typed for this syllable (e.g. "ni", "hk", "j;", "v" in Shuangpin; "zhong", "guo", "zho" in Quanpin).
    public let rawKeys: String
    /// Decoded valid Mandarin pinyin candidates in priority order (empty if partial or invalid).
    public let pinyinOptions: [String]
    /// For a 1-initial partial syllable, the initial string used for prefix stem lookup ("zh", "ch", "sh", "0", or single letter).
    public let partialInitial: String?
    /// For a multi-letter incomplete Quanpin prefix (e.g. "zho", "shua"), the raw prefix for syllable expansion.
    public let partialPrefix: String?
    /// Whether this syllable is complete (2 keys in Shuangpin, or a complete valid syllable in Quanpin).
    public let isComplete: Bool
    /// Whether this syllable came from a simultaneous chord (并击).
    public let isChord: Bool
    /// Whether ambiguous chord options should be ranked purely by corpus/user frequency.
    public let prioritizeByFrequency: Bool

    public init(
        rawKeys: String,
        pinyinOptions: [String],
        partialInitial: String?,
        partialPrefix: String? = nil,
        isComplete: Bool? = nil,
        isChord: Bool = false,
        prioritizeByFrequency: Bool = false
    ) {
        self.rawKeys = rawKeys
        self.pinyinOptions = pinyinOptions
        self.partialInitial = partialInitial
        self.partialPrefix = partialPrefix
        self.isComplete = isComplete ?? (rawKeys.count == 2)
        self.isChord = isChord
        self.prioritizeByFrequency = prioritizeByFrequency
    }

    public var primaryPinyin: String? { pinyinOptions.first }

    public var displayText: String {
        if let first = pinyinOptions.first {
            return first
        }
        if let partialPrefix, !partialPrefix.isEmpty {
            return partialPrefix
        }
        if let partial = partialInitial {
            return partial == "0" ? rawKeys : partial
        }
        return rawKeys
    }
}

public nonisolated struct ShuangpinParseResult: Equatable, Sendable {
    public let rawInput: String
    public let syllables: [ShuangpinSyllable]

    public var completeSyllables: [ShuangpinSyllable] {
        syllables.filter { $0.isComplete }
    }

    public var allCompleteSyllablesValid: Bool {
        completeSyllables.allSatisfy { !$0.pinyinOptions.isEmpty }
    }

    public var trailingPartialInitial: String? {
        guard let last = syllables.last, !last.isComplete else { return nil }
        return last.partialInitial
    }

    public var trailingPartialPrefix: String? {
        guard let last = syllables.last, !last.isComplete else { return nil }
        return last.partialPrefix
    }

    public var preeditText: String {
        syllables.map(\.displayText).joined(separator: " ")
    }
}

public nonisolated enum Shuangpin {
    private static let singleLetterInitials: Set<Character> = [
        "b", "p", "m", "f", "d", "t", "n", "l",
        "g", "k", "h", "j", "q", "x", "r", "z", "c", "s", "y", "w"
    ]

    /// Initials that can legally combine with final `ing` (`;` key in Microsoft / Sogou / Ziguang).
    public static let ingCompatibleInitialKeys: Set<Character> = [
        "b", "p", "m", "d", "t", "n", "l", "j", "q", "x", "y"
    ]

    private static let zeroInitialSyllables: Set<String> = [
        "a", "ai", "an", "ang", "ao",
        "e", "ei", "en", "eng", "er",
        "o", "ou"
    ]

    /// Complete set of all 414 valid Mandarin Pinyin syllables (aligned with rime-ice 8105 dictionary).
    public static let validSyllables: Set<String> = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biang", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cei", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fiao", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lun", "luo", "lv", "lve",
        "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu", "nuan", "nuo", "nv", "nve",
        "o", "ou",
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun",
        "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo",
        "sa", "sai", "san", "sang", "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou", "tu", "tuan", "tui", "tun", "tuo",
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun",
        "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun",
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo"
    ]

    public static func canAcceptSemicolonAsFinal(
        currentRawInput: String,
        scheme: ShuangpinScheme = .microsoft
    ) -> Bool {
        guard scheme.usesSemicolonFinal,
              currentRawInput.count % 2 == 1,
              let last = currentRawInput.last else {
            return false
        }
        return ingCompatibleInitialKeys.contains(Character(last.lowercased()))
    }

    public static func partialInitial(for key: Character, scheme: ShuangpinScheme = .microsoft) -> String? {
        let ch = Character(key.lowercased())
        if let special = scheme.specialInitials[ch] {
            return special
        }
        if singleLetterInitials.contains(ch) {
            return String(ch)
        }
        switch scheme.zeroInitialMode {
        case .fixedKey(let lead):
            return ch == lead ? "0" : nil
        case .selfLeading:
            return (ch == "a" || ch == "e" || ch == "o") ? "0" : nil
        case .both(let lead):
            return (ch == lead || ch == "a" || ch == "e" || ch == "o") ? "0" : nil
        }
    }

    /// Decode an ordered 2-key Shuangpin pair into valid Mandarin Pinyin syllable options.
    public static func decodePair(
        _ first: Character,
        _ second: Character,
        scheme: ShuangpinScheme = .microsoft
    ) -> [String] {
        let f = Character(first.lowercased())
        let s = Character(second.lowercased())
        let finals = scheme.finalMap[s] ?? []

        var results: [String] = []
        func appendValid(_ candidate: String) {
            if validSyllables.contains(candidate), !results.contains(candidate) {
                results.append(candidate)
            }
        }

        if let specialInitial = scheme.specialInitials[f] {
            for fin in finals {
                appendValid(specialInitial + fin)
            }
        } else if singleLetterInitials.contains(f) {
            let initStr = String(f)
            for fin in finals {
                appendValid(initStr + fin)
            }
        }

        func applyFixedZeroInitial(_ lead: Character) {
            guard f == lead else { return }
            for fin in finals {
                if zeroInitialSyllables.contains(fin) {
                    appendValid(fin)
                }
            }
        }

        func applySelfLeadingZeroInitial() {
            guard (f == "a" || f == "e" || f == "o"), scheme.specialInitials[f] == nil else {
                return
            }
            if f == s {
                appendValid(String(f))
            }
            let literal = String([f, s])
            if zeroInitialSyllables.contains(literal) {
                appendValid(literal)
            }
            for fin in finals {
                if fin.count >= 2, fin.first == f, zeroInitialSyllables.contains(fin) {
                    appendValid(fin)
                }
            }
        }

        switch scheme.zeroInitialMode {
        case .fixedKey(let lead):
            applyFixedZeroInitial(lead)
        case .selfLeading:
            applySelfLeadingZeroInitial()
        case .both(let lead):
            applySelfLeadingZeroInitial()
            applyFixedZeroInitial(lead)
        }

        return results
    }

    /// Decode a simultaneous 2-key chord `{first, second}`.
    /// When `allowAutoReorder` is true, if `(first, second)` is invalid and `(second, first)` is valid,
    /// automatically reorders; if both are valid, returns both options so CandidateEngine/Viterbi can disambiguate.
    public static func decodeChord(
        _ first: Character,
        _ second: Character,
        scheme: ShuangpinScheme = .microsoft,
        allowAutoReorder: Bool = true
    ) -> [String] {
        let forward = decodePair(first, second, scheme: scheme)
        guard allowAutoReorder, first.lowercased() != second.lowercased() else {
            return forward
        }
        let reverse = decodePair(second, first, scheme: scheme)
        if forward.isEmpty {
            return reverse
        }
        var merged = forward
        for py in reverse where !merged.contains(py) {
            merged.append(py)
        }
        return merged
    }

    /// Parse a raw sequential keystream into syllables.
    public static func parse(
        _ rawInput: String,
        scheme: ShuangpinScheme = .microsoft
    ) -> ShuangpinParseResult {
        let tokens = rawInput.lowercased().map { InputToken(rawKeys: String($0), isChord: false) }
        return parse(tokens: tokens, scheme: scheme, allowChordAutoReorder: false)
    }

    /// Parse a mixed stream of sequential and simultaneous chord tokens into syllables.
    public static func parse(
        tokens: [InputToken],
        scheme: ShuangpinScheme = .microsoft,
        allowChordAutoReorder: Bool = true
    ) -> ShuangpinParseResult {
        var syllables: [ShuangpinSyllable] = []
        var rawAll = ""
        var pendingSequentialChar: Character? = nil

        for token in tokens {
            let keys = Array(token.rawKeys.lowercased())
            rawAll.append(token.rawKeys.lowercased())

            if token.isChord, keys.count == 2 {
                // Flush any stray single sequential char first (shouldn't happen normally)
                if let stray = pendingSequentialChar {
                    syllables.append(
                        ShuangpinSyllable(
                            rawKeys: String(stray),
                            pinyinOptions: [],
                            partialInitial: partialInitial(for: stray, scheme: scheme)
                        )
                    )
                    pendingSequentialChar = nil
                }

                let c1 = keys[0]
                let c2 = keys[1]
                let options = decodeChord(c1, c2, scheme: scheme, allowAutoReorder: allowChordAutoReorder)
                // If only reverse was valid, normalize rawKeys display order to match decoded order
                let forwardEmpty = decodePair(c1, c2, scheme: scheme).isEmpty
                let normalizedRaw = (allowChordAutoReorder && forwardEmpty && !options.isEmpty)
                    ? String([c2, c1])
                    : String([c1, c2])
                syllables.append(
                    ShuangpinSyllable(
                        rawKeys: normalizedRaw,
                        pinyinOptions: options,
                        partialInitial: nil,
                        isChord: true,
                        prioritizeByFrequency: token.prioritizeByFrequency
                    )
                )
            } else {
                for ch in keys {
                    if let first = pendingSequentialChar {
                        let options = decodePair(first, ch, scheme: scheme)
                        syllables.append(
                            ShuangpinSyllable(
                                rawKeys: String([first, ch]),
                                pinyinOptions: options,
                                partialInitial: nil,
                                isChord: false
                            )
                        )
                        pendingSequentialChar = nil
                    } else {
                        pendingSequentialChar = ch
                    }
                }
            }
        }

        if let trailing = pendingSequentialChar {
            syllables.append(
                ShuangpinSyllable(
                    rawKeys: String(trailing),
                    pinyinOptions: [],
                    partialInitial: partialInitial(for: trailing, scheme: scheme),
                    isChord: false
                )
            )
        }

        return ShuangpinParseResult(rawInput: rawAll, syllables: syllables)
    }
}
