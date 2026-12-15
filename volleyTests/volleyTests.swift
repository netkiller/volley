//
//  volleyTests.swift
//  volleyTests
//
//  Unit tests for Microsoft Shuangpin parsing, candidate ranking, Viterbi composition, and InputSession.
//

import Foundation
import Testing
@testable import volley

struct volleyTests {

    private func loadCandidateEngine() throws -> CandidateEngine {
        let bundle = Bundle.main
        let url = bundle.url(forResource: "volley_dict", withExtension: "sqlite")
            ?? bundle.url(forResource: "volley_dict", withExtension: "sqlite", subdirectory: "Resources")
        let dbURL = try #require(url, "volley_dict.sqlite must be bundled in volley.app")
        let db = try #require(LexiconDatabase(path: dbURL.path), "LexiconDatabase should open successfully")
        return CandidateEngine(database: db)
    }

    @Test func testMicrosoftSchemeSingleSyllables() {
        // Common initials & finals
        #expect(Shuangpin.decodePair("n", "i") == ["ni"])
        #expect(Shuangpin.decodePair("h", "k") == ["hao"])
        #expect(Shuangpin.decodePair("v", "s") == ["zhong"])
        #expect(Shuangpin.decodePair("g", "o") == ["guo"])
        #expect(Shuangpin.decodePair("u", "d") == ["shuang"])
        #expect(Shuangpin.decodePair("p", "n") == ["pin"])
        #expect(Shuangpin.decodePair("w", "z") == ["wei"])
        #expect(Shuangpin.decodePair("r", "r") == ["ruan"])
        #expect(Shuangpin.decodePair("u", "u") == ["shu"])
        #expect(Shuangpin.decodePair("i", "i") == ["chi"])
        #expect(Shuangpin.decodePair("v", "i") == ["zhi"])
        #expect(Shuangpin.decodePair("x", "t") == ["xue"])
        #expect(Shuangpin.decodePair("y", "t") == ["yue"])
        #expect(Shuangpin.decodePair("k", "y") == ["kuai"])
        #expect(Shuangpin.decodePair("d", "m") == ["dian"])
        #expect(Shuangpin.decodePair("x", "x") == ["xie"])
        #expect(Shuangpin.decodePair("x", "c") == ["xiao"])
        #expect(Shuangpin.decodePair("q", "q") == ["qiu"])
        #expect(Shuangpin.decodePair("j", "w") == ["jia"])
        #expect(Shuangpin.decodePair("h", "w") == ["hua"])
        #expect(Shuangpin.decodePair("d", "v") == ["dui"])
        #expect(Shuangpin.decodePair("p", "g") == ["peng"])
        #expect(Shuangpin.decodePair("y", "b") == ["you"])
        #expect(Shuangpin.decodePair("i", "p") == ["chun"])
        #expect(Shuangpin.decodePair("x", "s") == ["xiong"])

        // Microsoft Shuangpin hallmark: `;` -> `ing`
        #expect(Shuangpin.decodePair("j", ";") == ["jing"])
        #expect(Shuangpin.decodePair("p", ";") == ["ping"])
        #expect(Shuangpin.decodePair("y", ";") == ["ying"])
        #expect(Shuangpin.decodePair("b", ";") == ["bing"])

        // Zero-initial `o` rules
        #expect(Shuangpin.decodePair("o", "a") == ["a"])
        #expect(Shuangpin.decodePair("o", "o") == ["o"])
        #expect(Shuangpin.decodePair("o", "e") == ["e"])
        #expect(Shuangpin.decodePair("o", "l") == ["ai"])
        #expect(Shuangpin.decodePair("o", "z") == ["ei"])
        #expect(Shuangpin.decodePair("o", "k") == ["ao"])
        #expect(Shuangpin.decodePair("o", "b") == ["ou"])
        #expect(Shuangpin.decodePair("o", "j") == ["an"])
        #expect(Shuangpin.decodePair("o", "f") == ["en"])
        #expect(Shuangpin.decodePair("o", "h") == ["ang"])
        #expect(Shuangpin.decodePair("o", "g") == ["eng"])
        #expect(Shuangpin.decodePair("o", "r") == ["er"])

        // ü / üe compatibility and luo > lo ordering
        #expect(Shuangpin.decodePair("n", "v").first == "nv")
        #expect(Shuangpin.decodePair("l", "v").first == "lv")
        #expect(Shuangpin.decodePair("n", "y") == ["nv"])
        #expect(Shuangpin.decodePair("l", "y") == ["lv"])
        #expect(Shuangpin.decodePair("n", "t") == ["nve"])
        #expect(Shuangpin.decodePair("l", "t") == ["lve"])
        #expect(Shuangpin.decodePair("l", "o") == ["luo", "lo"])
    }

    @Test func testContextualSemicolonDetection() {
        #expect(!Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: ""))
        #expect(!Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: "ni"))
        #expect(Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: "j"))
        #expect(Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: "bzj"))
        #expect(Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: "y"))
        #expect(!Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: "g"))
        #expect(!Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: "h"))
        #expect(!Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: "bzj;"))
    }

    @Test func testMultiSyllableParsing() {
        let parsed = Shuangpin.parse("wzrrudpn")
        #expect(parsed.preeditText == "wei ruan shuang pin")
        #expect(parsed.allCompleteSyllablesValid)
        #expect(parsed.trailingPartialInitial == nil)

        let partial = Shuangpin.parse("bzj")
        #expect(partial.preeditText == "bei j")
        #expect(partial.trailingPartialInitial == "j")

        let withIng = Shuangpin.parse("bzj;")
        #expect(withIng.preeditText == "bei jing")
    }

    @Test func testCandidateRankingAndViterbiComposition() throws {
        let engine = try loadCandidateEngine()

        // Exact 2-char words
        #expect(engine.candidates(forRawInput: "nihk").candidates.first?.text == "你好")
        #expect(engine.candidates(forRawInput: "vsgo").candidates.first?.text == "中国")
        #expect(engine.candidates(forRawInput: "bzj;").candidates.first?.text == "北京")
        #expect(engine.candidates(forRawInput: "udpn").candidates.first?.text == "双拼")
        #expect(engine.candidates(forRawInput: "wzrr").candidates.first?.text == "微软")
        #expect(engine.candidates(forRawInput: "ojqr").candidates.first?.text == "安全")

        // Partial trailing initial ("nih" -> "ni h" should contain "你好")
        let partialCandidates = engine.candidates(forRawInput: "nih").candidates.map(\.text)
        #expect(partialCandidates.contains("你好"))

        // Multi-word sentence composition via Viterbi: "wzrrudpn" -> "微软双拼"
        let composed = engine.candidates(forRawInput: "wzrrudpn").candidates.first
        #expect(composed?.text == "微软双拼")
        #expect(composed?.consumedKeyCount == 8)

        // Longer sentence: "woxihr" -> "我喜欢" (wo xi huan = wo xi hr)
        let like = engine.candidates(forRawInput: "woxihr").candidates.first
        #expect(like?.text == "我喜欢")
    }

    @Test func testInputSessionPartialCommitAndNavigation() throws {
        let engine = try loadCandidateEngine()
        let session = InputSession(engine: engine, pageSize: 5)

        for ch in "wzrrudpn" {
            session.appendKey(ch)
        }
        #expect(session.isComposing)
        #expect(session.candidates.first?.text == "微软双拼")

        // Find the 2-char prefix candidate "微软" and commit it -> should leave "udpn"
        let prefixIndex = try #require(session.candidates.firstIndex(where: { $0.text == "微软" }))
        // Navigate to it
        for _ in 0..<prefixIndex {
            session.moveSelectionRight()
        }
        let firstCommit = session.commitHighlightedCandidate()
        #expect(firstCommit.committedText == "微软")
        #expect(firstCommit.hasRemainingComposition == true)
        #expect(session.rawBuffer == "udpn")
        #expect(session.candidates.first?.text == "双拼")

        let secondCommit = session.commitHighlightedCandidate()
        #expect(secondCommit.committedText == "双拼")
        #expect(secondCommit.hasRemainingComposition == false)
        #expect(!session.isComposing)
    }

    @Test func testPunctuationMapper() {
        let mapper = PunctuationMapper()
        #expect(mapper.map(",") == "，")
        #expect(mapper.map(".") == "。")
        #expect(mapper.map(";") == "；")
        #expect(mapper.map("\"") == "“")
        #expect(mapper.map("\"") == "”")
        #expect(mapper.map("'") == "‘")
        #expect(mapper.map("'") == "’")
    }

    @Test func testUserFrequencyMemoryAndAutoLearnPhrase() throws {
        let bundle = Bundle.main
        let url = bundle.url(forResource: "volley_dict", withExtension: "sqlite")
            ?? bundle.url(forResource: "volley_dict", withExtension: "sqlite", subdirectory: "Resources")
        let dbURL = try #require(url)
        let sysDB = try #require(LexiconDatabase(path: dbURL.path))
        let userDB = try #require(UserLexiconDatabase(path: ":memory:"))
        let engine = CandidateEngine(database: sysDB, userDatabase: userDB)
        let session = InputSession(engine: engine, pageSize: 5)

        // Default #1 for "nihk" is "你好", #2 is "拟好"
        for ch in "nihk" { session.appendKey(ch) }
        #expect(session.candidates.first?.text == "你好")
        let secondIdx = try #require(session.candidates.firstIndex(where: { $0.text == "拟好" }))
        for _ in 0..<secondIdx { session.moveSelectionRight() }
        let picked = session.commitHighlightedCandidate()
        #expect(picked.committedText == "拟好")

        // Next time typing "nihk", "拟好" should immediately be #1!
        for ch in "nihk" { session.appendKey(ch) }
        #expect(session.candidates.first?.text == "拟好")
        session.clear()

        // Clearing user memory restores default ranking
        userDB.clearAll()
        #expect(userDB.totalEntryCount() == 0)
        for ch in "nihk" { session.appendKey(ch) }
        #expect(session.candidates.first?.text == "你好")
        session.clear()
    }

    @Test func testAllShuangpinSchemes() throws {
        let engine = try loadCandidateEngine()

        // 微软拼音: 北京 = bzj;, 安全 = ojqr
        #expect(engine.candidates(forRawInput: "bzj;", scheme: .microsoft).candidates.first?.text == "北京")
        #expect(engine.candidates(forRawInput: "ojqr", scheme: .microsoft).candidates.first?.text == "安全")

        // 小鹤双拼: 你好 = nihc, 北京 = bwjk, 小河/小鹤 = xnhe, 安全 = anqr, 昂 = ah
        #expect(engine.candidates(forRawInput: "nihc", scheme: .xiaohe).candidates.first?.text == "你好")
        #expect(engine.candidates(forRawInput: "bwjk", scheme: .xiaohe).candidates.first?.text == "北京")
        #expect(engine.candidates(forRawInput: "xnhe", scheme: .xiaohe).candidates.map(\.text).contains("小鹤"))
        #expect(engine.candidates(forRawInput: "anqr", scheme: .xiaohe).candidates.first?.text == "安全")
        #expect(Shuangpin.decodePair("a", "h", scheme: .xiaohe) == ["ang"])
        #expect(!Shuangpin.canAcceptSemicolonAsFinal(currentRawInput: "j", scheme: .xiaohe))

        // 自然码: 北京 = bzjy, 支持直拼 an 与 o 引导 oj
        #expect(engine.candidates(forRawInput: "bzjy", scheme: .ziranma).candidates.first?.text == "北京")
        #expect(engine.candidates(forRawInput: "anqr", scheme: .ziranma).candidates.first?.text == "安全")
        #expect(engine.candidates(forRawInput: "ojqr", scheme: .ziranma).candidates.first?.text == "安全")

        // 搜狗双拼: 北京 = bzj;, 略 = lt
        #expect(engine.candidates(forRawInput: "bzj;", scheme: .sogou).candidates.first?.text == "北京")
        #expect(engine.candidates(forRawInput: "lt", scheme: .sogou).candidates.first?.text == "略")

        // 智能ABC: 中国 = asgo, 双拼 = vtpc, 北京 = bqjy
        #expect(engine.candidates(forRawInput: "asgo", scheme: .abc).candidates.first?.text == "中国")
        #expect(engine.candidates(forRawInput: "vtpc", scheme: .abc).candidates.first?.text == "双拼")
        #expect(engine.candidates(forRawInput: "bqjy", scheme: .abc).candidates.first?.text == "北京")

        // 紫光双拼: 中国 = uhgo, 北京 = bkj;, 紫光 = zigg
        #expect(engine.candidates(forRawInput: "uhgo", scheme: .ziguang).candidates.first?.text == "中国")
        #expect(engine.candidates(forRawInput: "bkj;", scheme: .ziguang).candidates.first?.text == "北京")
        #expect(engine.candidates(forRawInput: "zigg", scheme: .ziguang).candidates.first?.text == "紫光")

        // 拼音加加: 中国 = vygo, 北京 = bwjq, 加加 = jbjb
        #expect(engine.candidates(forRawInput: "vygo", scheme: .pinyinjj).candidates.first?.text == "中国")
        #expect(engine.candidates(forRawInput: "bwjq", scheme: .pinyinjj).candidates.first?.text == "北京")
        #expect(Shuangpin.decodePair("a", "g", scheme: .pinyinjj) == ["ang"])

        // 国标双拼: 中国 = vsgo, 北京 = bbjj, 安全 = afqw (零声母用 A)
        #expect(engine.candidates(forRawInput: "vsgo", scheme: .gb).candidates.first?.text == "中国")
        #expect(engine.candidates(forRawInput: "bbjj", scheme: .gb).candidates.first?.text == "北京")
        #expect(engine.candidates(forRawInput: "afqw", scheme: .gb).candidates.first?.text == "安全")

        // Every scheme builds 3 valid keyboard rows & non-empty notes
        for scheme in ShuangpinScheme.allCases {
            #expect(scheme.keyboardRows.count == 3)
            #expect(!scheme.notes.isEmpty)
        }
    }

    @Test func testChordedShuangpinAndAutoReorder() throws {
        let engine = try loadCandidateEngine()
        let session = InputSession(engine: engine, scheme: .microsoft, pageSize: 5)

        // 1. Unambiguous reversed chords (final hits before initial):
        //    (e, d) -> de (的), (;, j) -> jing, (o, w) -> wo (我), (a, o) -> a (啊)
        #expect(Shuangpin.decodeChord("e", "d", scheme: .microsoft) == ["de"])
        #expect(Shuangpin.decodeChord(";", "j", scheme: .microsoft) == ["jing"])
        #expect(Shuangpin.decodeChord("o", "w", scheme: .microsoft) == ["wo"])
        #expect(Shuangpin.decodeChord("a", "o", scheme: .microsoft) == ["a"])

        // 2. Ambiguous single-syllable simultaneous chord: (s, v) -> zhong (中) beats sui
        session.appendChord("s", "v", prioritizeByFrequency: true)
        #expect(session.candidates.first?.text == "中")
        #expect(session.preeditText == "zhong")

        // Backspace removes the entire 2-key chord in one press
        session.deleteBackward()
        #expect(!session.isComposing)

        // 3. Multi-syllable reversed chords: {s, v} + {g, o} -> 中国 (zhong guo)
        session.appendChord("s", "v", prioritizeByFrequency: true)
        session.appendChord("g", "o", prioritizeByFrequency: true)
        #expect(session.candidates.first?.text == "中国")
        #expect(session.preeditText == "zhong guo")
        session.clear()

        // 4. Both chords reversed: {z, b} + {;, j} -> 北京 (bei jing)
        session.appendChord("z", "b", prioritizeByFrequency: true)
        session.appendChord(";", "j", prioritizeByFrequency: true)
        #expect(session.candidates.first?.text == "北京")
        #expect(session.preeditText == "bei jing")
        session.clear()

        // 5. 3-syllable Viterbi chorded sentence with ALL chords reversed: {o, w} + {i, x} + {r, h} -> 我喜欢
        session.appendChord("o", "w", prioritizeByFrequency: true)
        session.appendChord("i", "x", prioritizeByFrequency: true)
        session.appendChord("r", "h", prioritizeByFrequency: true)
        #expect(session.candidates.first?.text == "我喜欢")
        #expect(session.preeditText == "wo xi huan")
        session.clear()

        // 6. Works with Xiaohe scheme too: {w, b} + {k, j} -> 北京
        session.scheme = .xiaohe
        session.appendChord("w", "b", prioritizeByFrequency: true)
        session.appendChord("k", "j", prioritizeByFrequency: true)
        #expect(session.candidates.first?.text == "北京")
        session.clear()
    }

    @Test func testQuanpinAndPinyinKeyboardLayouts() throws {
        let engine = try loadCandidateEngine()
        let session = InputSession(engine: engine, inputMode: .quanpin, pageSize: 5)

        // Full Quanpin words & sentences
        #expect(engine.candidates(forQuanpin: "nihao").candidates.first?.text == "你好")
        #expect(engine.candidates(forQuanpin: "zhongguo").candidates.first?.text == "中国")
        #expect(engine.candidates(forQuanpin: "beijing").candidates.first?.text == "北京")
        #expect(engine.candidates(forQuanpin: "weiruanshuangpin").candidates.first?.text == "微软双拼")
        #expect(engine.candidates(forQuanpin: "xi'an").candidates.first?.text == "西安")

        // Partial mid-syllable prefixes
        #expect(engine.candidates(forQuanpin: "zho").candidates.map(\.text).contains("中"))
        #expect(engine.candidates(forQuanpin: "zhongg").candidates.first?.text == "中国")

        // Partial commit in Quanpin: "zhongguo" -> pick "中" (5 chars), leaves "guo"
        for ch in "zhongguo" { session.appendKey(ch) }
        #expect(session.candidates.first?.text == "中国")
        let zhongIdx = try #require(session.candidates.firstIndex(where: { $0.text == "中" && $0.consumedKeyCount == 5 }))
        for _ in 0..<zhongIdx { session.moveSelectionRight() }
        let c1 = session.commitHighlightedCandidate()
        #expect(c1.committedText == "中")
        #expect(c1.hasRemainingComposition == true)
        #expect(session.rawBuffer == "guo")
        #expect(session.candidates.map(\.text).contains("国"))
        session.clear()

        // Verify QWERTY, Dvorak, Colemak-DH all contain all 26 unique letters a-z across 3x10 rows
        for layout in PinyinKeyboardLayout.allCases {
            let rows = layout.keyboardRows
            #expect(rows.count == 3)
            #expect(rows.allSatisfy { $0.count == 10 })
            let letters = Set(rows.flatMap { $0 }.map(\.character).filter { $0 >= "a" && $0 <= "z" })
            #expect(letters.count == 26)
        }
        // Spot-check Dvorak & Colemak-DH physical key remappings (physical F = keyCode 3)
        #expect(PinyinKeyboardLayout.qwerty.character(forKeyCode: 3) == "f")
        #expect(PinyinKeyboardLayout.dvorak.character(forKeyCode: 3) == "u")
        #expect(PinyinKeyboardLayout.colemakDH.character(forKeyCode: 3) == "t")
    }
}
