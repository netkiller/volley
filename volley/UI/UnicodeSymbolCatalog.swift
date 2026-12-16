//
//  UnicodeSymbolCatalog.swift
//  volley
//
//  Comprehensive Unicode emoji, symbol, punctuation, math, enclosed numeral,
//  flag, and character catalog for the expanded 5 × N candidate panel.
//

import AppKit
import CoreText
import Foundation

enum UnicodeSymbolCategoryID: String, CaseIterable, Identifiable, Equatable {
    case emoji
    case symbols
    case flags
    case punctuation
    case math
    case numbers
    case animals
    case food
    case activities
    case travel
    case objects
    case letters

    var id: String { rawValue }

    var shortTitle: String {
        switch self {
        case .emoji: return "表情"
        case .symbols: return "符号"
        case .flags: return "国旗"
        case .punctuation: return "标点"
        case .math: return "数学"
        case .numbers: return "序号"
        case .animals: return "动物"
        case .food: return "美食"
        case .activities: return "活动"
        case .travel: return "旅行"
        case .objects: return "物品"
        case .letters: return "字符"
        }
    }

    var iconText: String {
        switch self {
        case .emoji: return "😀"
        case .symbols: return "★"
        case .flags: return "🇨🇳"
        case .punctuation: return "【】"
        case .math: return "∑"
        case .numbers: return "①"
        case .animals: return "🐶"
        case .food: return "🍜"
        case .activities: return "⚽️"
        case .travel: return "✈️"
        case .objects: return "💡"
        case .letters: return "αΩ"
        }
    }

    var tooltip: String {
        switch self {
        case .emoji: return "表情与人物 Emoji"
        case .symbols: return "常用符号、箭头、按键与几何图形"
        case .flags: return "世界各国/地区国旗与特殊旗帜"
        case .punctuation: return "中英文标点与括号"
        case .math: return "数学运算、分数、上下标与单位"
        case .numbers: return "带圈/括号数字、罗马数字与月份序号"
        case .animals: return "动物、植物与自然"
        case .food: return "美食、水果与饮品"
        case .activities: return "运动、娱乐与节庆"
        case .travel: return "旅行、交通、地标与天气"
        case .objects: return "日常物品、办公、科技与工具"
        case .letters: return "拼音声调、希腊/俄语/假名与制表符"
        }
    }

    var isEmojiStyle: Bool {
        switch self {
        case .emoji, .flags, .animals, .food, .activities, .travel, .objects:
            return true
        case .symbols, .punctuation, .math, .numbers, .letters:
            return false
        }
    }
}

enum CandidatePanelTab: Equatable, Hashable {
    case candidates
    case unicode(UnicodeSymbolCategoryID)
}

enum UnicodeSymbolCatalog {
    private static var cache: [UnicodeSymbolCategoryID: [String]] = [:]

    private static let baseFont: CTFont = {
        if let uiFont = CTFontCreateUIFontForLanguage(.system, 16, nil) {
            return uiFont
        }
        return CTFontCreateWithName("HelveticaNeue" as CFString, 16, nil)
    }()

    static func items(for category: UnicodeSymbolCategoryID) -> [String] {
        if let cached = cache[category] {
            return cached
        }
        let raw = rawItems(for: category)
        var seen = Set<String>()
        seen.reserveCapacity(raw.count)
        var filtered: [String] = []
        filtered.reserveCapacity(raw.count)
        for item in raw {
            guard !item.isEmpty, seen.insert(item).inserted else { continue }
            if canRender(item) {
                filtered.append(item)
            }
        }
        cache[category] = filtered
        return filtered
    }

    private static func canRender(_ str: String) -> Bool {
        let cfStr = str as CFString
        let len = CFStringGetLength(cfStr)
        guard len > 0 else { return false }
        let attr = NSAttributedString(string: str, attributes: [.font: baseFont as NSFont])
        let line = CTLineCreateWithAttributedString(attr)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else {
            return false
        }
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { return false }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            if glyphs.contains(0) {
                return false
            }
        }
        return true
    }

    private static func splitGraphemes(_ text: String) -> [String] {
        text.compactMap { ch in
            if ch.isWhitespace || ch.isNewline { return nil }
            return String(ch)
        }
    }

    private static func scalarRange(_ range: ClosedRange<UInt32>, excluding: Set<UInt32> = []) -> [String] {
        var result: [String] = []
        result.reserveCapacity(Int(range.upperBound - range.lowerBound + 1))
        for value in range {
            guard !excluding.contains(value), let scalar = UnicodeScalar(value) else { continue }
            if scalar.properties.generalCategory == .unassigned
                || scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .format
                || scalar.properties.generalCategory == .surrogate
                || scalar.properties.generalCategory == .privateUse {
                continue
            }
            let s = String(scalar)
            if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            result.append(s)
        }
        return result
    }

    private static func flagEmoji(forISOCode code: String) -> String? {
        let upper = code.uppercased()
        guard upper.count == 2 else { return nil }
        var scalars = String.UnicodeScalarView()
        for ch in upper.unicodeScalars {
            guard ch.value >= 0x41 && ch.value <= 0x5A,
                  let regional = UnicodeScalar(0x1F1E6 + (ch.value - 0x41)) else {
                return nil
            }
            scalars.append(regional)
        }
        return String(scalars)
    }

    // MARK: - Raw Category Data

    private static func rawItems(for category: UnicodeSymbolCategoryID) -> [String] {
        switch category {
        case .emoji:
            return emojiItems()
        case .symbols:
            return symbolItems()
        case .flags:
            return flagItems()
        case .punctuation:
            return punctuationItems()
        case .math:
            return mathItems()
        case .numbers:
            return numberItems()
        case .animals:
            return animalItems()
        case .food:
            return foodItems()
        case .activities:
            return activityItems()
        case .travel:
            return travelItems()
        case .objects:
            return objectItems()
        case .letters:
            return letterItems()
        }
    }

    private static func emojiItems() -> [String] {
        splitGraphemes("""
        😀😃😄😁😆😅🤣😂🙂🙃🫠😉😊😇🥰😍🤩😘😗☺️😚😙🥲😋😛😜🤪😝🤑🤗🤭🫢🫣🤫🤔🫡🤐🤨😐😑😶🫥😶‍🌫️😏😒🙄😬😮‍💨🤥🫨🙂‍↔️🙂‍↕️😌😔😪🤤😴😷🤒🤕🤢🤮🤧🥵🥶🥴😵😵‍💫🤯🤠🥳🥸😎🤓🧐😕🫤😟🙁☹️😮😯😲😳🥺🥹😦😧😨😰😥😢😭😱😖😣😞😓😩😫🥱😤😡😠🤬😈👿💀☠️💩🤡👹👺👻👽👾🤖😺😸😹😻😼😽🙀😿😾🙈🙉🙊
        💌💘💝💖💗💓💞💕💟❣️💔❤️‍🔥❤️‍🩹❤️🩷🧡💛💚💙🩵💜🤎🖤🩶🤍💋💯💢💥💫💦💨🕳️💬👁️‍🗨️🗨️🗯️💭💤
        👋🤚🖐️✋🖖🫱🫲🫳🫴🫷🫸👌🤌🤏✌️🤞🫰🤟🤘🤙👈👉👆🖕👇☝️🫵👍👎✊👊🤛🤜👏🙌🫶👐🤲🤝🙏✍️💅🤳💪🦾🦿🦵🦶👂🦻👃🧠🫀🫁🦷🦴👀👁️👅👄🫦
        👶🧒👦👧🧑👱👨🧔👨‍🦰👨‍🦱👨‍🦳👨‍🦲👩👩‍🦰👩‍🦱👩‍🦳👩‍🦲👱‍♀️👱‍♂️🧓👴👵🙍‍♂️🙍‍♀️🙎‍♂️🙎‍♀️🙅‍♂️🙅‍♀️🙆‍♂️🙆‍♀️💁‍♂️💁‍♀️🙋‍♂️🙋‍♀️🧏‍♂️🧏‍♀️🙇‍♂️🙇‍♀️🤦‍♂️🤦‍♀️🤷‍♂️🤷‍♀️👮‍♂️👮‍♀️🕵️‍♂️🕵️‍♀️💂‍♂️💂‍♀️🥷👷‍♂️👷‍♀️🫅🤴👸👳‍♂️👳‍♀️👲🧕🤵‍♂️🤵‍♀️👰‍♂️👰‍♀️🤰🫃🫄🤱🎅🤶🦸‍♂️🦸‍♀️🦹‍♂️🦹‍♀️🧙‍♂️🧙‍♀️🧚‍♂️🧚‍♀️🧛‍♂️🧛‍♀️🧜‍♂️🧜‍♀️🧝‍♂️🧝‍♀️🧞‍♂️🧞‍♀️🧟‍♂️🧟‍♀️🧌💆‍♂️💆‍♀️💇‍♂️💇‍♀️🚶‍♂️🚶‍♀️🧍‍♂️🧍‍♀️🧎‍♂️🧎‍♀️🏃‍♂️🏃‍♀️💃🕺👯‍♂️👯‍♀️🧖‍♂️🧖‍♀️🧗‍♂️🧗‍♀️🤺🏇⛷️🏂🏌️‍♂️🏌️‍♀️🏄‍♂️🏄‍♀️🚣‍♂️🚣‍♀️🏊‍♂️🏊‍♀️🏋️‍♂️🏋️‍♀️🚴‍♂️🚴‍♀️🚵‍♂️🚵‍♀️🤸‍♂️🤸‍♀️🤼‍♂️🤼‍♀️🤽‍♂️🤽‍♀️🤾‍♂️🤾‍♀️🤹‍♂️🤹‍♀️🧘‍♂️🧘‍♀️🛀🛌🧑‍💻👨‍💻👩‍💻🧑‍🔬🧑‍🎨🧑‍🚀🧑‍✈️🧑‍🍳🧑‍🎓🧑‍🏫🧑‍⚕️🧑‍⚖️🧑‍🔧🧑‍🌾🧑‍🚒🧑‍🎤👯👭👫👬💏💑👪🗣️👤👥🫂👣
        """)
    }

    private static func symbolItems() -> [String] {
        var items = splitGraphemes("""
        ★☆✦✧✩✪✫✬✭✮✯✰✱✲✳✴✵✶✷✸✹✺✻✼✽✾✿❀❁❂❃❄️❅❆❇❈❉❊❋
        ✓✔✕✖✗✘❌⭕️✅☑️✔️➕➖➗✖️❗️❓‼️⁉️⚠️⛔️🚫💯🔥✨⚡☀️☁️☂️☃️☄️
        ⌘⌥⇧⌃⇪⌫⌦⏎↩↪⇥⇤⎋⏏⌤⌧⌨️🖱️
        ←→↑↓↔↕↖↗↘↙↩↪↺↻⇐⇒⇑⇓⇔⇕➔➘➙➚➛➜➝➞➟➠➡➢➣➤➥➦➧➨➩➪➫➬➭➮➯➰➱➲➳➴➵➶➷➸➹➺➻➼➽➾
        ♥♡❤❥❣♠♤♣♧♦♢♤♡♢♧
        ©®™℠℗§¶†‡•‣◦⁃※⁂‰‱℃℉°′″№℡™
        ¥$€£₩₽₹₿¢¤฿₫₴₦₱₲₵₸₺₼₾
        ♩♪♫♬♭♮♯𝄞𝄢
        ♈♉♊♋♌♍♎♏♐♑♒♓⛎
        ♔♕♖♗♘♙♚♛♜♝♞♟
        ⚀⚁⚂⚃⚄⚅☯☮☸☪✝☦✡🔯☤⚕⚖⚒⚔⚙⚛⚜⚠⚡⚪⚫🔴🟠🟡🟢🔵🟣🟤⬛⬜◼◻◾◽▪️▫️🔶🔷🔸🔹🔺🔻💠🔘🔳🔲
        ■□▢▣▤▥▦▧▨▩▪▫▬▭▮▯▰▱▲△▴▵▶▷▸▹►▻▼▽▾▿◀◁◂◃◄◅◆◇◈◉◊○◌◍◎●◐◑◒◓◔◕◖◗◘◙◚◛◜◝◞◟◠◡◢◣◤◥◦◧◨◩◪◫◬◭◮◯
        ☰☱☲☳☴☵☶☷
        """)
        // Append full Unicode Miscellaneous Symbols, Dingbats, Arrows, Geometric Shapes, Mahjong, Playing Cards
        items += scalarRange(0x2190...0x21FF) // Arrows
        items += scalarRange(0x25A0...0x25FF) // Geometric Shapes
        items += scalarRange(0x2600...0x26FF) // Miscellaneous Symbols
        items += scalarRange(0x2700...0x27BF) // Dingbats
        items += scalarRange(0x1F000...0x1F02B) // Mahjong Tiles
        items += scalarRange(0x1F0A0...0x1F0DF) // Playing Cards
        items += splitGraphemes("""
        🏧🚮🚰♿🚹🚺🚻🚼🚾🛂🛃🛄🛅⚠️🚸⛔🚫🚳🚭🚯🚱🚷📵🔞☢️☣️⬆️↗️➡️↘️⬇️↙️⬅️↖️↕️↔️↩️↪️⤴️⤵️🔃🔄🔙🔚🔛🔜🔝🛐⚛️🕉️✡️☸️☯️✝️☦️☪️☮️🕎🔯🪯♈♉♊♋♌♍♎♏♐♑♒♓⛎🔀🔁🔂▶️⏩⏭️⏯️◀️⏪⏮️🔼⏫🔽⏬⏸️⏹️⏺️⏏️🎦🔅🔆📶🛜📳📴♀️♂️⚧️✖️➕➖➗🟰♾️‼️⁉️❓❔❕❗〰️💱💲⚕️♻️⚜️🔱📛🔰⭕✅☑️✔️❌❎➰➿〽️✳️✴️❇️©️®️™️#️⃣*️⃣0️⃣1️⃣2️⃣3️⃣4️⃣5️⃣6️⃣7️⃣8️⃣9️⃣🔟🔠🔡🔢🔣🔤🅰️🆎🅱️🆑🆒🆓ℹ️🆔Ⓜ️🆕🆖🅾️🆗🅿️🆘🆙🆚🈁🈂️🈷️🈶🈯🉐🈹🈚🈲🉑🈸🈴🈳㊗️㊙️🈺🈵🔴🟠🟡🟢🔵🟣🟤⚫⚪🟥🟧🟨🟩🟦🟪🟫⬛⬜◼️◻️◾◽▪️▫️🔶🔷🔸🔹🔺🔻💠🔘🔳🔲
        """)
        return items
    }

    private static func flagItems() -> [String] {
        var items = splitGraphemes("🏁🚩🎌🏴🏳️🏳️‍🌈🏳️‍⚧️🏴‍☠️🇺🇳🇪🇺")
        // Most commonly used regions first, followed by all remaining official ISO 3166-1 alpha-2 codes
        let prioritizedISO = [
            "CN", "HK", "MO", "TW", "US", "GB", "JP", "KR", "SG", "CA",
            "AU", "NZ", "FR", "DE", "IT", "ES", "PT", "NL", "BE", "CH",
            "AT", "SE", "NO", "DK", "FI", "IE", "RU", "UA", "PL", "CZ",
            "GR", "TR", "IN", "TH", "VN", "MY", "ID", "PH", "BR", "MX",
            "AR", "CL", "CO", "PE", "ZA", "EG", "SA", "AE", "IL", "IR"
        ]
        let allISO = [
            "AD", "AE", "AF", "AG", "AI", "AL", "AM", "AO", "AQ", "AR", "AS", "AT", "AU", "AW", "AX", "AZ",
            "BA", "BB", "BD", "BE", "BF", "BG", "BH", "BI", "BJ", "BL", "BM", "BN", "BO", "BQ", "BR", "BS", "BT", "BV", "BW", "BY", "BZ",
            "CA", "CC", "CD", "CF", "CG", "CH", "CI", "CK", "CL", "CM", "CN", "CO", "CP", "CR", "CU", "CV", "CW", "CX", "CY", "CZ",
            "DE", "DG", "DJ", "DK", "DM", "DO", "DZ",
            "EA", "EC", "EE", "EG", "EH", "ER", "ES", "ET", "EU",
            "FI", "FJ", "FK", "FM", "FO", "FR",
            "GA", "GB", "GD", "GE", "GF", "GG", "GH", "GI", "GL", "GM", "GN", "GP", "GQ", "GR", "GS", "GT", "GU", "GW", "GY",
            "HK", "HM", "HN", "HR", "HT", "HU",
            "IC", "ID", "IE", "IL", "IM", "IN", "IO", "IQ", "IR", "IS", "IT",
            "JE", "JM", "JO", "JP",
            "KE", "KG", "KH", "KI", "KM", "KN", "KP", "KR", "KW", "KY", "KZ",
            "LA", "LB", "LC", "LI", "LK", "LR", "LS", "LT", "LU", "LV", "LY",
            "MA", "MC", "MD", "ME", "MF", "MG", "MH", "MK", "ML", "MM", "MN", "MO", "MP", "MQ", "MR", "MS", "MT", "MU", "MV", "MW", "MX", "MY", "MZ",
            "NA", "NC", "NE", "NF", "NG", "NI", "NL", "NO", "NP", "NR", "NU", "NZ",
            "OM",
            "PA", "PE", "PF", "PG", "PH", "PK", "PL", "PM", "PN", "PR", "PS", "PT", "PW", "PY",
            "QA",
            "RE", "RO", "RS", "RU", "RW",
            "SA", "SB", "SC", "SD", "SE", "SG", "SH", "SI", "SJ", "SK", "SL", "SM", "SN", "SO", "SR", "SS", "ST", "SV", "SX", "SY", "SZ",
            "TA", "TC", "TD", "TF", "TG", "TH", "TJ", "TK", "TL", "TM", "TN", "TO", "TR", "TT", "TV", "TW", "TZ",
            "UA", "UG", "UM", "UN", "US", "UY", "UZ",
            "VA", "VC", "VE", "VG", "VI", "VN", "VU",
            "WF", "WS",
            "XK",
            "YE", "YT",
            "ZA", "ZM", "ZW"
        ]
        for code in prioritizedISO + allISO {
            if let flag = flagEmoji(forISOCode: code) {
                items.append(flag)
            }
        }
        // UK subdivision flags
        items += ["🏴󠁧󠁢󠁥󠁮󠁧󠁿", "🏴󠁧󠁢󠁳󠁣󠁴󠁿", "🏴󠁧󠁢󠁷󠁬󠁳󠁿"]
        return items
    }

    private static func punctuationItems() -> [String] {
        var items = splitGraphemes("""
        ，。、；：？！…—·～﹏
        “”‘’「」『』《》〈〉【】〔〕〖〗〘〙〚〛（）［］｛｝
        ,.!?;:'"`~-–—―•·…‧′″‴
        ()[]{}<>«»‹›„“‚‘
        /\\|¦_¯@#&*+=%^$¥€£
        ︵︶︷︸︹︺︻︼︽︾︿﹀﹁﹂﹃﹄
        """)
        items += scalarRange(0x3001...0x301F) // CJK Symbols & Punctuation
        items += scalarRange(0x2010...0x204F) // General Punctuation
        return items
    }

    private static func mathItems() -> [String] {
        var items = splitGraphemes("""
        +-×÷=≠≈≡≢≤≥<>≪≫±∓∞∝
        ∑∏∫∬∭∮∯∰√∛∜∂∇∆
        ∈∉∋∌⊂⊃⊄⊅⊆⊇⊈⊉∪∩∅∖
        ∀∃∄¬∧∨⊻⊼⊽⇒⇐⇔⊢⊣⊤⊥
        ∴∵∶∷∠∡∢⊥∥∦≅∽≃≄≆≇≉≊≌≍≎≏≐≑≒≓≔≕≖≗≙≚≛≜≝≞≟
        ⊕⊖⊗⊘⊙⊚⊛⊜⊝⊞⊟⊠⊡
        ½⅓⅔¼¾⅕⅖⅗⅘⅙⅚⅐⅛⅜⅝⅞⅑⅒
        ⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ
        ₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎ₐₑₒₓ
        °′″℃℉‰‱ÅΩ℧µℓℏ№
        ㎜㎝㎞㎡㎥㏄㎎㎏㎐㎑㎒㎓㎔㎷㎸㎾㎿㏂㏘
        """)
        items += scalarRange(0x2200...0x22FF) // Mathematical Operators
        items += scalarRange(0x2150...0x218B) // Number Forms & Fractions
        items += scalarRange(0x3371...0x33DF) // CJK Compatibility Units
        return items
    }

    private static func numberItems() -> [String] {
        var items = splitGraphemes("""
        ①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳
        ㉑㉒㉓㉔㉕㉖㉗㉘㉙㉚㉛㉜㉝㉞㉟㊱㊲㊳㊴㊵㊶㊷㊸㊹㊺㊻㊼㊽㊾㊿
        ❶❷❸❹❺❻❼❽❾❿⓫⓬⓭⓮⓯⓰⓱⓲⓳⓴
        ⑴⑵⑶⑷⑸⑹⑺⑻⑼⑽⑾⑿⒀⒁⒂⒃⒄⒅⒆⒇
        ⒈⒉⒊⒋⒌⒍⒎⒏⒐⒑⒒⒓⒔⒕⒖⒗⒘⒙⒚⒛
        ㈠㈡㈢㈣㈤㈥㈦㈧㈨㈩
        ㊀㊁㊂㊃㊄㊅㊆㊇㊈㊉
        ⅠⅡⅢⅣⅤⅥⅦⅧⅨⅩⅪⅫⅬⅭⅮⅯ
        ⅰⅱⅲⅳⅴⅵⅶⅷⅸⅹⅺⅻⅼⅽⅾⅿ
        零一二三四五六七八九十百千万亿
        壹贰叁肆伍陆柒捌玖拾佰仟萬億
        """)
        items += scalarRange(0x24B6...0x24E9) // Circled Latin Letters A-Z, a-z
        items += scalarRange(0x32C0...0x32CB) // Ideographic Telegraph Months ㋀-㋋
        items += scalarRange(0x33E0...0x33FE) // Ideographic Telegraph Days ㏠-㏾
        return items
    }

    private static func animalItems() -> [String] {
        splitGraphemes("""
        🐶🐱🐭🐹🐰🦊🐻🐼🐻‍❄️🐨🐯🦁🐮🐷🐽🐸🐵🙈🙉🙊🐒🐔🐧🐦🐤🐣🐥🦆🦅🦉🦇🐺🐗🐴🦄🐝🪱🐛🦋🐌🐞🐜🪰🪲🪳🦟🦗🕷️🕸️🦂🐢🐍🦎🦖🦕🐙🦑🦐🦞🦀🐡🐠🐟🐬🐳🐋🦈🐊🐅🐆🦓🦍🦧🦣🐘🦛🦏🐪🐫🦒🦘🦬🐃🐂🐄🐎🐖🐏🐑🦙🐐🦌🐕🐩🦮🐕‍🦺🐈🐈‍⬛🪶🐓🦃🦤🦚🦜🦢🦩🕊️🐇🦝🦨🦡🦫🦦🦥🐁🐀🐿️🦔🐾🐉🐲
        🌵🎄🌲🌳🌴🪵🌱🌿☘️🍀🎍🪴🎋🍃🍂🍁🪺🪹🍄🐚🪨🌾💐🌷🌹🥀🪷🌺🌸🌼🌻🌞🌝🌛🌜🌚🌕🌖🌗🌘🌑🌒🌓🌔🌙🌎🌍🌏🪐💫⭐️🌟✨⚡️☄️💥🔥🌪️🌈☀️🌤️⛅️🌥️☁️🌦️🌧️⛈️🌩️🌨️❄️☃️⛄️🌬️💨💧💦🫧☔️☂️🌊🌫️
        """)
    }

    private static func foodItems() -> [String] {
        splitGraphemes("""
        🍏🍎🍐🍊🍋🍋‍🟩🍌🍉🍇🍓🫐🍈🍒🍑🥭🍍🥥🥝🍅🍆🥑🥦🥬🥒🌶️🫑🌽🥕🫒🧄🧅🥔🍠🫚🥐🥯🍞🥖🥨🧀🥚🍳🧈🥞🧇🥓🥩🍗🍖🦴🌭🍔🍟🍕🫓🥪🥙🧆🌮🌯🫔🥗🥘🫕🥫🍝🍜🍲🍛🍣🍱🥟🦪🍤🍙🍚🍘🍥🥠🥮🍢🍡🍧🍨🍦🥧🧁🍰🎂🍮🍭🍬🍫🍿🍩🍪🌰🥜🫘🍯
        🥛🍼🫖☕️🍵🧃🥤🧋🫙🍶🍺🍻🥂🍷🫗🥃🍸🍹🧉🍾🧊🥄🍴🍽️🥣🥡🥢🧂
        """)
    }

    private static func activityItems() -> [String] {
        splitGraphemes("""
        ⚽️🏀🏈⚾️🥎🎾🏐🏉🥏🎱🪀🏓🏸🏒🏑🥍🏏🪃🥅⛳️🪁🏹🎣🤿🥊🥋🎽🛹🛼🛷⛸️🥌🎿⛷️🏂🪂🏋️‍♀️🏋️‍♂️🤼‍♀️🤼‍♂️🤸‍♀️🤸‍♂️⛹️‍♀️⛹️‍♂️🤺🤾‍♀️🤾‍♂️🏌️‍♀️🏌️‍♂️🏇🧘‍♀️🧘‍♂️🏄‍♀️🏄‍♂️🏊‍♀️🏊‍♂️🤽‍♀️🤽‍♂️🚣‍♀️🚣‍♂️🧗‍♀️🧗‍♂️🚵‍♀️🚵‍♂️🚴‍♀️🚴‍♂️
        🏆🥇🥈🥉🏅🎖️🏵️🎗️🎫🎟️🎪🤹‍♀️🤹‍♂️🎭🩰🎨🎬🎤🎧🎼🎹🥁🪘🎷🎺🪗🎸🪕🎻🪈🎲♟️🎯🎳🎮🎰🧩
        🎉🎊🎈🎂🎀🎁🎆🎇🧨✨🎄🎃🎋🎍🎎🎏🎐🎑🧧🪅🪩
        """)
    }

    private static func travelItems() -> [String] {
        splitGraphemes("""
        🚗🚕🚙🚌🚎🏎️🚓🚑🚒🚐🛻🚚🚛🚜🦯🦽🦼🛴🚲🛵🏍️🛺🚨🚔🚍🚘🚖🚡🚠🚟🚃🚋🚞🚝🚄🚅🚈🚂🚆🚇🚊🚉✈️🛫🛬🛩️💺🛰️🚀🛸🚁🛶⛵️🚤🛥️🛳️⛴️🚢⚓️🪝⛽️🚧🚦🚥🚏🗺️🗿🗽🗼🏰🏯🏟️🎡🎢🎠⛲️⛱️🏖️🏝️🏜️🌋⛰️🏔️🗻🏕️⛺️🛖🏠🏡🏘️🏚️🏗️🏭🏢🏬🏣🏤🏥🏦🏨🏪🏫🏩💒🏛️⛪️🕌🕍🛕🕋⛩️🛤️🛣️🗾🎑🏞️🌅🌄🌠🎇🎆🌇🌆🏙️🌃🌌🌉🌁
        ⌚️⏱️⏲️🕰️🕛🕧🕐🕜🕑🕝🕒🕞🕓🕟🕔🕠🕕🕡🕖🕢🕗🕣🕘🕤🕙🕥🕚🕦
        """)
    }

    private static func objectItems() -> [String] {
        splitGraphemes("""
        📱📲💻⌨️🖥️🖨️🖱️🖲️🕹️🗜️💽💾💿📀📼📷📸📹🎥📽️🎞️📞☎️📟📠📺📻🎙️🎚️🎛️🧭⏰⏳⌛️📡🔋🪫🔌💡🔦🕯️🪔🧯🛢️💸💵💴💶💷🪙💰💳💎⚖️🪜🧰🪛🔧🔨⚒️🛠️⛏️🪚🔩⚙️🪤🧱⛓️⛓️‍💥🧲🔫💣🧨🪓🔪🗡️⚔️🛡️🚬⚰️🪦⚱️🏺🔮📿🧿🪬💈⚗️🔭🔬🕳️🩻🩹🩺💊💉🩸🧬🦠🧫🧪🌡️🧹🪠🧺🧻🚽🚰🚿🛁🛀🧼🪥🪒🧽🪣🧴🛎️🔑🗝️🚪🪑🛋️🛏️🛌🧸🪆🖼️🪞🪟🛍️🛒🎁🎈🎏🎀🪄🪅🎊🎉🎎🏮🎐🧧✉️📩📨📧💌📥📤📦🏷️🪧📪📫📬📭📮📯📜📃📄📑🧾📊📈📉🗒️🗓️📆📅🗑️📇🗃️🗳️🗄️📋📁📂🗂️🗞️📰📓📔📒📕📗📘📙📚📖🔖🧷🔗📎🖇️📐📏🧮📌📍✂️🖊️🖋️✒️🖌️🖍️📝✏️🔍🔎🔏🔐🔒🔓
        👓🕶️🥽🥼🦺👔👕👖🧣🧤🧥🧦👗👘🥻🩱🩲🩳👙👚👛👜👝🎒🩴👞👟🥾🥿👠👡🩰👢👑👒🎩🎓🧢🪖⛑️💄💍💼☂️🌂
        """)
    }

    private static func letterItems() -> [String] {
        var items = splitGraphemes("""
        āáǎàēéěèīíǐìōóǒòūúǔùǖǘǚǜüêńňǹ
        ĀÁǍÀĒÉĚÈĪÍǏÌŌÓǑÒŪÚǓÙǕǗǙǛÜ
        ΑΒΓΔΕΖΗΘΙΚΛΜΝΞΟΠΡΣΤΥΦΧΨΩ
        αβγδεζηθικλμνξοπρστυφχψω
        АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ
        абвгдеёжзийклмнопрстуфхцчшщъыьэюя
        ─━│┃┌┍┎┏┐┑┒┓└┕┖┗┘┙┚┛├┝┞┟┠┡┢┣┤┥┦┧┨┩┪┫┬┭┮┯┰┱┲┳┴┵┶┷┸┹┺┻┼┽┾┿╀╁╂╃╄╅╆╇╈╉╊╋═║╔╗╚╝╠╣╦╩╬╭╮╯╰╱╲╳
        ▀▁▂▃▄▅▆▇█▉▊▋▌▍▎▏▐░▒▓▔▕▖▗▘▙▚▛▜▝▞▟
        """)
        items += scalarRange(0x3041...0x3096) // Hiragana
        items += scalarRange(0x30A1...0x30FA) // Katakana
        items += scalarRange(0x3105...0x3129) // Bopomofo
        items += scalarRange(0x00C0...0x00FF, excluding: [0x00D7, 0x00F7]) // Latin-1 Accented Letters
        items += scalarRange(0x2801...0x28FF) // Braille Patterns
        return items
    }
}
