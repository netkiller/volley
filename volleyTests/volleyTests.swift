//
//  volleyTests.swift
//  volleyTests
//
//  Unit tests for Microsoft Shuangpin parsing, candidate ranking, Viterbi composition, and InputSession.
//

import AppKit
import Foundation
import Testing
@testable import volley

struct volleyTests {

    private func loadLexiconDatabase() throws -> LexiconDatabase {
        let bundle = Bundle.main
        let url = bundle.url(forResource: "volley_dict", withExtension: "sqlite")
            ?? bundle.url(forResource: "volley_dict", withExtension: "sqlite", subdirectory: "Resources")
        let dbURL = try #require(url, "volley_dict.sqlite must be bundled in volley.app")
        return try #require(LexiconDatabase(path: dbURL.path), "LexiconDatabase should open successfully")
    }

    private func loadCandidateEngine() throws -> CandidateEngine {
        return CandidateEngine(database: try loadLexiconDatabase())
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
        #expect(mapper.map("`") == "·")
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

        // Even if the default #1 ("借口") was committed many times before, explicitly picking #2 ("接口")
        // must immediately promote "接口" to #1 on the very next lookup.
        for _ in 0..<11 {
            userDB.recordSelection(pinyin: "jie kou", word: "借口", promoteToTop: false)
        }
        // Microsoft Shuangpin: jie = jx, kou = kb
        for ch in "jxkb" { session.appendKey(ch) }
        #expect(session.candidates.first?.text == "借口")
        let jiekouIdx = try #require(session.candidates.firstIndex(where: { $0.text == "接口" }))
        #expect(jiekouIdx > 0)
        let pickedJiekou = session.commitCandidate(atIndex: jiekouIdx)
        #expect(pickedJiekou?.committedText == "接口")

        for ch in "jxkb" { session.appendKey(ch) }
        #expect(session.candidates.first?.text == "接口")

        // Accidental Space commit followed by immediate Backspace deletion should revert the frequency bump
        let accidental = session.commitHighlightedCandidate()
        #expect(accidental.committedText == "接口")
        let countAfterCommit = userDB.exactMatches(forPinyin: "jie kou").first(where: { $0.word == "接口" })?.useCount
        session.handleIdleBackspace()
        session.handleIdleBackspace()
        let countAfterUndo = userDB.exactMatches(forPinyin: "jie kou").first(where: { $0.word == "接口" })?.useCount
        #expect(countAfterCommit != nil && countAfterUndo == countAfterCommit! - 1)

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

    @Test func testLLMModelCatalogAndCompletionEngine() throws {
        // 1. Verify all 5 preset models produce valid mirror & official URLs
        #expect(LLMModelCatalog.presets.count == 5)
        for preset in LLMModelCatalog.presets {
            let msURL = LLMModelCatalog.downloadURL(for: preset, mirror: .modelScope)
            let mirrorURL = LLMModelCatalog.downloadURL(for: preset, mirror: .hfMirror)
            let officialURL = LLMModelCatalog.downloadURL(for: preset, mirror: .huggingFace)
            #expect(msURL.host == (preset.modelScopeRepoID != nil ? "modelscope.cn" : "hf-mirror.com"))
            #expect(mirrorURL.host == "hf-mirror.com")
            #expect(officialURL.host == "huggingface.co")
            #expect(mirrorURL.path.hasSuffix(preset.fileName))
            #expect(LLMModelCatalog.downloadCandidateURLs(for: preset, primaryMirror: .modelScope).count >= 2)
        }

        // 2. Context extraction requires >= 4 Han chars, rejects finished sentences, and isolates current line
        #expect(CompletionEngine.extractUsableContext(from: "") == nil)
        #expect(CompletionEngine.extractUsableContext(from: "好") == nil)
        #expect(CompletionEngine.extractUsableContext(from: "关于这") == nil)
        #expect(CompletionEngine.extractUsableContext(from: "12345") == nil)
        #expect(CompletionEngine.extractUsableContext(from: "今天天气非常好。") == nil)
        #expect(CompletionEngine.extractUsableContext(from: "你觉得怎么样？") == nil)
        #expect(CompletionEngine.extractUsableContext(from: "第一行\n今天下午的会议") == "今天下午的会议")

        // 3. Output sanitization: strips <think>, stops at newline, strips echoed tail, stops at sentence end
        let s1 = CompletionEngine.sanitize(
            rawOutput: "<think>思考中</think>将于三点在会议室召开。请大家准时参加。\n第二行",
            context: "今天下午的会议",
            maxChars: 12
        )
        #expect(s1 == "将于三点在会议室召开。")

        // Strips echoed context suffix ("会议")
        let s2 = CompletionEngine.sanitize(
            rawOutput: "会议将于三点开始，请准时到场。",
            context: "今天下午的会议",
            maxChars: 12
        )
        #expect(s2 == "将于三点开始，")

        // Rejects degenerate repetition, 1-char noise, and punctuation-only output
        #expect(CompletionEngine.sanitize(rawOutput: "的的的的的", context: "你好世界", maxChars: 12) == nil)
        #expect(CompletionEngine.sanitize(rawOutput: "。。。", context: "你好世界", maxChars: 12) == nil)
        #expect(CompletionEngine.sanitize(rawOutput: "的", context: "你好世界", maxChars: 12) == nil)

        // 4. Confidence cliff filtering suppresses low-confidence off-topic hallucinations (e.g. finance)
        let lowConfidenceHallucination: [LLMTokenProb] = [
            LLMTokenProb(token: "公司", probability: 0.11),
            LLMTokenProb(token: "财务", probability: 0.06),
            LLMTokenProb(token: "报表", probability: 0.42)
        ]
        #expect(
            CompletionEngine.sanitize(
                rawOutput: "公司财务报表",
                context: "今天我们聊一下",
                maxChars: 12,
                tokenProbabilities: lowConfidenceHallucination
            ) == nil
        )

        // Cuts cleanly right before the low-confidence cliff and strips trailing dangling particle "的"
        let cliffTokens: [LLMTokenProb] = [
            LLMTokenProb(token: "讨论", probability: 0.72),
            LLMTokenProb(token: "一下", probability: 0.56),
            LLMTokenProb(token: "的", probability: 0.38),
            LLMTokenProb(token: "财务", probability: 0.05),
            LLMTokenProb(token: "预算", probability: 0.48)
        ]
        let cliffSanitized = CompletionEngine.sanitize(
            rawOutput: "讨论一下的财务预算",
            context: "今天下午的会议主要",
            maxChars: 12,
            tokenProbabilities: cliffTokens
        )
        #expect(cliffSanitized == "讨论一下")

        // Parses llama-server completion_probabilities in both logprob and prob formats
        let parsedProbs = LocalLLMServerManager.parseTokenProbabilities(from: [
            ["token": "讨论", "logprob": log(0.75)],
            ["token": "一下", "prob": 0.55]
        ])
        #expect(parsedProbs.count == 2)
        #expect(parsedProbs[0].token == "讨论")
        #expect(abs(parsedProbs[0].probability - 0.75) < 0.001)
        #expect(parsedProbs[1].token == "一下")
        #expect(abs(parsedProbs[1].probability - 0.55) < 0.001)

        // 5. Context ring buffer tracks commits, backspace, and newline reset
        let buffer = CompletionContextBuffer(capacity: 32)
        buffer.append("你好")
        buffer.append("世界")
        #expect(buffer.text == "你好世界")
        buffer.deleteLastCharacter()
        #expect(buffer.text == "你好世")
        buffer.append("\n新段落")
        #expect(buffer.text == "新段落")
    }

    @Test func testDomainLexiconParserAndCandidateBoosting() throws {
        let db = try loadLexiconDatabase()

        // 1. Multi-format parser: Rime .dict.yaml + reversed pinyin\tword + unspaced pinyin + pure Hanzi auto-pinyin
        let rimeYAML = """
        ---
        name: custom_demo
        version: "1.0"
        ...
        # comment line
        情绪价值\tqing xu jia zhi\t100000
        tou chan bi\t投产比\t90000
        核磁共振\thecigongzhen\t80000
        量子计算
        """
        let parsed = LexiconFileParser.parse(
            content: rimeYAML,
            isYAMLHint: true,
            pinyinResolver: { db.resolvePinyin(forHanziWord: $0) }
        )
        #expect(parsed.count == 4)
        #expect(parsed.contains(where: { $0.word == "情绪价值" && $0.pinyin == "qing xu jia zhi" }))
        #expect(parsed.contains(where: { $0.word == "投产比" && $0.pinyin == "tou chan bi" }))
        #expect(parsed.contains(where: { $0.word == "核磁共振" && $0.pinyin == "he ci gong zhen" }))
        #expect(parsed.contains(where: { $0.word == "量子计算" && $0.pinyin == "liang zi ji suan" }))

        // 2. Domain index boosts domain terms to #1 in CandidateEngine and clears immediately when disabled
        let domainIndex = DomainLexiconIndex()
        domainIndex.replaceAll(with: parsed)
        let engine = CandidateEngine(database: db, userDatabase: nil, domainIndex: domainIndex)

        let boosted = engine.candidates(forQuanpin: "touchangbi").candidates
        _ = boosted
        let tcb = engine.candidates(forQuanpin: "touchanbi").candidates
        #expect(tcb.first?.text == "投产比")
        let qxjz = engine.candidates(forQuanpin: "qingxujiazhi").candidates
        #expect(qxjz.first?.text == "情绪价值")

        // Instant unload when toggled OFF
        domainIndex.replaceAll(with: [])
        #expect(domainIndex.entryCount == 0)
    }

    @Test func testEnglishWordPredictionAndCasing() throws {
        let predictor = try #require(EnglishWordPredictor(bundle: Bundle.main))
        #expect(predictor.totalWordCount > 10_000)

        // Lowercase frequency-ranked predictions
        let th = predictor.predictions(forPrefix: "th", limit: 5)
        #expect(th.first?.word == "the")
        #expect(th.first?.completionSuffix == "e")

        // Singular forms rank ahead of their higher-corpus-frequency plurals
        let pic = predictor.predictions(forPrefix: "pic", limit: 5, useUserMemory: false)
        #expect(pic.first?.word == "picture")
        #expect(pic.dropFirst().first?.word == "pictures")

        let ser = predictor.predictions(forPrefix: "ser", limit: 5, useUserMemory: false)
        #expect(ser.first?.word == "service")

        let cat = predictor.predictions(forPrefix: "cat", limit: 5, useUserMemory: false)
        #expect(cat.first?.word == "category")

        // Non-plural exceptions (e.g. "does" vs "doe") must not be inverted
        let doe = predictor.predictions(forPrefix: "do", limit: 10, useUserMemory: false)
        if let doesIdx = doe.firstIndex(where: { $0.word == "does" }),
           let doeIdx = doe.firstIndex(where: { $0.word == "doe" }) {
            #expect(doesIdx < doeIdx)
        }

        // Title-case preservation
        let impl = predictor.predictions(forPrefix: "Impl", limit: 5)
        #expect(impl.contains(where: { $0.word == "Implement" && $0.completionSuffix == "ement" }))

        // ALL-CAPS preservation
        let upper = predictor.predictions(forPrefix: "KUBER", limit: 5)
        #expect(upper.first?.word == "KUBERNETES")
        #expect(upper.first?.completionSuffix == "NETES")

        // Single character or non-letter returns empty
        #expect(predictor.predictions(forPrefix: "t").isEmpty)
        #expect(predictor.predictions(forPrefix: "v2").isEmpty)

        // Dynamic frequency adjustment & out-of-vocabulary new word learning (promoted at >= 2 inputs)
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("volley-en-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let content = "the\nthink\nthing\nimplore\nimplement\nimplementation\n"
        let learned = EnglishWordPredictor(wordListContent: content, userStorageURL: tempFile)

        // Known word frequency promotion ("implore" overtakes "implement")
        #expect(learned.predictions(forPrefix: "imp").first?.word == "implore")
        learned.recordWordCommit("implement")
        #expect(learned.predictions(forPrefix: "imp").first?.word == "implement")

        // Unknown word "netkiller": 1st input does not pollute predictions; 2nd input promotes it!
        learned.recordWordCommit("netkiller")
        #expect(learned.predictions(forPrefix: "netk").isEmpty)
        learned.recordWordCommit("netkiller")
        #expect(learned.predictions(forPrefix: "netk").first?.word == "netkiller")
        #expect(learned.predictions(forPrefix: "netk").first?.completionSuffix == "iller")

        // Mixed-case custom word preservation ("MacBook")
        learned.recordWordCommit("MacBook")
        learned.recordWordCommit("MacBook")
        #expect(learned.predictions(forPrefix: "Mac").first?.word == "MacBook")
        #expect(learned.predictions(forPrefix: "Mac").first?.completionSuffix == "Book")
    }

    @Test func testHIDKeyMappingAndFormatting() {
        // Letters, digits, function keys, keypad, and PC PrtSc/ScrLk/Pause
        #expect(HIDKeyMapping.macKeyCode(forHIDUsage: 0x04) == 0)   // A
        #expect(HIDKeyMapping.macKeyCode(forHIDUsage: 0x1E) == 18)  // 1
        #expect(HIDKeyMapping.macKeyCode(forHIDUsage: 0x3A) == 122) // F1
        #expect(HIDKeyMapping.macKeyCode(forHIDUsage: 0x59) == 83)  // Keypad 1
        #expect(HIDKeyMapping.macKeyCode(forHIDUsage: 0x46) == 105) // PrtSc -> F13
        #expect(HIDKeyMapping.macKeyCode(forHIDUsage: 0x47) == 107) // ScrLk -> F14
        #expect(HIDKeyMapping.macKeyCode(forHIDUsage: 0x48) == 113) // Pause -> F15
        #expect(HIDKeyMapping.formatShortcut(keyCode: 107, modifiers: [], hidUsage: 0x47) == "ScrLk")
        #expect(HIDKeyMapping.formatShortcut(keyCode: 113, modifiers: [], hidUsage: 0x48) == "Pause")

        #expect(HIDKeyMapping.hidUsage(forMacKeyCode: 0) == 0x04)
        #expect(HIDKeyMapping.hidUsage(forMacKeyCode: 122) == 0x3A)

        // Modifier detection
        #expect(HIDKeyMapping.isModifierHIDUsage(0xE0))
        #expect(HIDKeyMapping.isModifierHIDUsage(0xE7))
        #expect(!HIDKeyMapping.isModifierHIDUsage(0x04))
        #expect(HIDKeyMapping.isModifierKeyCode(56)) // Shift
        #expect(!HIDKeyMapping.isModifierKeyCode(0)) // A

        // Display names
        #expect(HIDKeyMapping.formatShortcut(keyCode: 122, modifiers: []) == "F1")
        #expect(HIDKeyMapping.formatShortcut(keyCode: 83, modifiers: []) == "小键盘 1")
        #expect(HIDKeyMapping.formatShortcut(keyCode: 0, modifiers: [.shift]) == "⇧A")
        #expect(HIDKeyMapping.formatShortcut(keyCode: 18, modifiers: [.control, .option]) == "⌃⌥1")
    }

    @Test func testKeyboardDeviceFilteringDeduplicationAndMacros() throws {
        // 1. Device filtering: accepts real keyboards/keypads, ignores mice & non-keyboard usage pages
        let builtIn = KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1,
            primaryUsage: 6,
            product: "Apple Internal Keyboard / Trackpad",
            manufacturer: "Apple Inc.",
            vendorID: 0x05AC,
            productID: 0x0342,
            locationID: 0x100,
            serial: "",
            transport: "SPI",
            isBuiltIn: true
        )
        #expect(builtIn != nil)
        #expect(builtIn?.isBuiltIn == true)

        let mouse = KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1,
            primaryUsage: 2,
            product: "Magic Mouse",
            manufacturer: "Apple Inc.",
            vendorID: 0x05AC,
            productID: 0x030D,
            locationID: 0x200,
            serial: "",
            transport: "Bluetooth",
            isBuiltIn: false
        )
        #expect(mouse == nil)

        // 2. Deduplication of multi-interface keyboard + numbering of two identical keyboards on different USB ports
        let kbdA1 = try #require(KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1, primaryUsage: 6,
            product: "Keychron Q1", manufacturer: "Keychron",
            vendorID: 0x3434, productID: 0x0101, locationID: 0x01100000,
            serial: "", transport: "USB", isBuiltIn: false
        ))
        let kbdA1SecondInterface = try #require(KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1, primaryUsage: 6,
            product: "Keychron Q1", manufacturer: "",
            vendorID: 0x3434, productID: 0x0101, locationID: 0x01100000,
            serial: "", transport: "USB", isBuiltIn: false
        ))
        let kbdA2 = try #require(KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1, primaryUsage: 6,
            product: "Keychron Q1", manufacturer: "Keychron",
            vendorID: 0x3434, productID: 0x0101, locationID: 0x02200000,
            serial: "", transport: "USB", isBuiltIn: false
        ))

        let normalized = KeyboardDeviceManager.deduplicateAndNormalize([kbdA1, kbdA1SecondInterface, kbdA2, builtIn!])
        #expect(normalized.count == 3) // builtIn + 2 distinct physical Keychron Q1 keyboards
        #expect(normalized[0].isBuiltIn == true)
        #expect(normalized[1].displayName == "Keychron Q1 #1")
        #expect(normalized[2].displayName == "Keychron Q1 #2")
        #expect(normalized[1].id != normalized[2].id)

        // 3. Settings persistence: roles & macros across reload
        let suiteName = "volley.keyboard.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = VolleySettings(defaults: defaults)
        #expect(settings.keyboardRole(for: builtIn!) == .chinese) // default

        let extEnglish = try #require(KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1, primaryUsage: 6,
            product: "Logitech MX Keys", manufacturer: "Logitech",
            vendorID: 0x046D, productID: 0xC52B, locationID: 0x03300000,
            serial: "", transport: "USB", isBuiltIn: false
        ))

        settings.setKeyboardRole(.english, for: builtIn!) // built-in keyboard stays locked to default (.chinese)
        settings.setKeyboardRole(.english, for: extEnglish)
        settings.setKeyboardRole(.macro, for: kbdA1)

        let macro1 = KeyboardMacro(
            keyCode: 122, // F1
            hidUsage: 0x3A,
            modifierRawValue: 0,
            keyDisplayName: "F1",
            outputText: "您好，请问有什么可以帮您？"
        )
        settings.addOrUpdateMacro(macro1, for: kbdA1)

        // Same key updates output text rather than creating duplicate entries
        let macro1Updated = KeyboardMacro(
            keyCode: 122,
            hidUsage: 0x3A,
            modifierRawValue: 0,
            keyDisplayName: "F1",
            outputText: "欢迎使用 Volley 速录！"
        )
        settings.addOrUpdateMacro(macro1Updated, for: kbdA1)

        let macro2 = KeyboardMacro(
            keyCode: 0, // A with Shift
            hidUsage: 0x04,
            modifierRawValue: HIDKeyMapping.normalizedModifierRawValue([.shift]),
            keyDisplayName: "⇧A",
            outputText: "netkiller@me.com"
        )
        settings.addOrUpdateMacro(macro2, for: kbdA1)

        // Reload from UserDefaults to verify persistence
        let reloaded = VolleySettings(defaults: defaults)
        #expect(reloaded.keyboardRole(for: builtIn!) == .chinese)
        #expect(reloaded.keyboardRole(for: extEnglish) == .english)
        #expect(reloaded.keyboardRole(for: kbdA1) == .macro)
        #expect(reloaded.macros(forDeviceID: kbdA1.id).count == 2)

        // Macro matching
        let hit1 = reloaded.matchingMacro(
            forDeviceID: kbdA1.id,
            vendorID: kbdA1.vendorID,
            productID: kbdA1.productID,
            keyCode: 122,
            hidUsage: 0x3A,
            modifiers: []
        )
        #expect(hit1?.outputText == "欢迎使用 Volley 速录！")

        // Modifier mismatch must not trigger
        let missMod = reloaded.matchingMacro(
            forDeviceID: kbdA1.id,
            vendorID: kbdA1.vendorID,
            productID: kbdA1.productID,
            keyCode: 0,
            hidUsage: 0x04,
            modifiers: []
        )
        #expect(missMod == nil)

        let hit2 = reloaded.matchingMacro(
            forDeviceID: kbdA1.id,
            vendorID: kbdA1.vendorID,
            productID: kbdA1.productID,
            keyCode: 0,
            hidUsage: 0x04,
            modifiers: [.shift]
        )
        #expect(hit2?.outputText == "netkiller@me.com")

        // Moving the same keyboard to another USB port (new locationID) still resolves via unique VID:PID fallback
        let hitMovedPort = reloaded.matchingMacro(
            forDeviceID: "3434:0101:loc:09990000",
            vendorID: 0x3434,
            productID: 0x0101,
            connectedIDs: ["3434:0101:loc:09990000"],
            keyCode: 122,
            hidUsage: 0x3A,
            modifiers: []
        )
        #expect(hitMovedPort?.outputText == "欢迎使用 Volley 速录！")

        // Delete macro
        reloaded.deleteMacro(id: hit1!.id, for: kbdA1)
        #expect(reloaded.macros(forDeviceID: kbdA1.id).count == 1)
    }

    @Test func testControlKeyIconTokensAndMacroActionEvents() throws {
        // 1. Control/modifier keys render with SF Symbol icon tokens
        let cmdOTokens = HIDKeyMapping.shortcutTokens(
            keyCode: 31, // kVK_ANSI_O
            modifierRawValue: HIDKeyMapping.normalizedModifierRawValue([.command])
        )
        #expect(cmdOTokens.count == 2)
        #expect(cmdOTokens[0].sfSymbol == "command")
        #expect(cmdOTokens[1].sfSymbol == nil)
        #expect(cmdOTokens[1].label == "O")

        let ctrlOptShiftTokens = HIDKeyMapping.shortcutTokens(
            keyCode: 36, // Return
            modifierRawValue: HIDKeyMapping.normalizedModifierRawValue([.control, .option, .shift])
        )
        #expect(ctrlOptShiftTokens.map(\.sfSymbol) == ["control", "option", "shift", "return"])

        let standaloneOption = HIDKeyMapping.shortcutTokens(keyCode: 58, modifierRawValue: 0) // kVK_Option
        #expect(standaloneOption.count == 1)
        #expect(standaloneOption[0].sfSymbol == "option")

        // 2. All three macro event types (输入文本, 功能键, 运行脚本) persist & match cleanly
        let suiteName = "volley.macro.events.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let kbd = try #require(KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1, primaryUsage: 6,
            product: "Macro Pad", manufacturer: "Volley",
            vendorID: 0x1234, productID: 0x5678, locationID: 0x1000,
            serial: "MP001", transport: "USB", isBuiltIn: false
        ))

        let settings = VolleySettings(defaults: defaults)
        settings.setKeyboardRole(.macro, for: kbd)

        let tempOutputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("volley-macro-script-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: tempOutputURL) }
        let scriptCmd = "echo hello > \(tempOutputURL.path)"

        let scriptMacro = KeyboardMacro(
            keyCode: 31, // O
            hidUsage: 0x12,
            modifierRawValue: HIDKeyMapping.normalizedModifierRawValue([.command]),
            keyDisplayName: "⌘O",
            actionType: .runScript,
            scriptCommand: scriptCmd
        )
        let fnMacro = KeyboardMacro(
            keyCode: 122, // F1
            hidUsage: 0x3A,
            modifierRawValue: 0,
            keyDisplayName: "F1",
            actionType: .functionKey,
            functionKeyID: MacroFunctionKey.volumeUp.rawValue
        )
        settings.addOrUpdateMacro(scriptMacro, for: kbd)
        settings.addOrUpdateMacro(fnMacro, for: kbd)

        let reloaded = VolleySettings(defaults: defaults)
        let matchedScript = try #require(reloaded.matchingMacro(
            forDeviceID: kbd.id,
            vendorID: kbd.vendorID,
            productID: kbd.productID,
            keyCode: 31,
            hidUsage: 0x12,
            modifiers: [.command]
        ))
        #expect(matchedScript.actionType == .runScript)
        #expect(matchedScript.scriptCommand == scriptCmd)

        let matchedFn = try #require(reloaded.matchingMacro(
            forDeviceID: kbd.id,
            vendorID: kbd.vendorID,
            productID: kbd.productID,
            keyCode: 122,
            hidUsage: 0x3A,
            modifiers: []
        ))
        #expect(matchedFn.actionType == .functionKey)
        #expect(matchedFn.resolvedFunctionKey == .volumeUp)

        // 3. Execute the shell script macro and verify the generated file content
        let execResult = MacroExecutionManager.runZshScriptSynchronously(matchedScript.scriptCommand)
        #expect(execResult.exitCode == 0)
        let generatedText = try String(contentsOf: tempOutputURL, encoding: .utf8)
        #expect(generatedText.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")

        // 4. Multi-interface NKRO gaming keyboard (e.g. Sino Wealth 258A:002A "Gaming KB")
        // whose active NKRO interface reports primary=(1,128) with (1,6) in DeviceUsagePairs
        let nkroInterface = KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1,
            primaryUsage: 128,
            usagePairs: [
                ["DeviceUsagePage": 1, "DeviceUsage": 128],
                ["DeviceUsagePage": 12, "DeviceUsage": 1],
                ["DeviceUsagePage": 1, "DeviceUsage": 6],
                ["DeviceUsagePage": 1, "DeviceUsage": 2],
            ],
            product: "Gaming KB",
            manufacturer: "",
            vendorID: 0x258A,
            productID: 0x002A,
            locationID: 0x00140000,
            serial: "",
            transport: "USB",
            isBuiltIn: false
        )
        let bootInterface = KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1,
            primaryUsage: 6,
            usagePairs: [["DeviceUsagePage": 1, "DeviceUsage": 6]],
            product: "Gaming KB",
            manufacturer: "",
            vendorID: 0x258A,
            productID: 0x002A,
            locationID: 0x00140000,
            serial: "",
            transport: "USB",
            isBuiltIn: false
        )
        let unwrappedNKRO = try #require(nkroInterface)
        let unwrappedBoot = try #require(bootInterface)
        #expect(unwrappedNKRO.id == "258A:002A:loc:00140000")
        #expect(unwrappedNKRO.id == unwrappedBoot.id)
        let deduped = KeyboardDeviceManager.deduplicateAndNormalize([unwrappedNKRO, unwrappedBoot])
        #expect(deduped.count == 1)
    }

    @Test func testMorseCodeDecodingTimingAndSettingsPersistence() throws {
        // 1. ITU Morse code table decoding
        #expect(MorseCodeTable.decode("...") == "S")
        #expect(MorseCodeTable.decode("---") == "O")
        #expect(MorseCodeTable.decode(".-") == "A")
        #expect(MorseCodeTable.decode("-.-.") == "C")
        #expect(MorseCodeTable.decode("--.-") == "Q")
        #expect(MorseCodeTable.decode(".----") == "1")
        #expect(MorseCodeTable.decode("-----") == "0")
        #expect(MorseCodeTable.decode("..--..") == "?")
        #expect(MorseCodeTable.decode("........") == nil)
        #expect(MorseCodeTable.visualDisplay(for: ".-") == "·−")

        // 2. Straight key adaptive timing
        var straight = MorseStraightKeyTiming()
        #expect(straight.classify(pressDurationMs: 85) == .dot)
        #expect(straight.classify(pressDurationMs: 320) == .dash)
        #expect(straight.characterGapMs >= 280 && straight.characterGapMs <= 620)
        #expect(straight.wordGapMs >= 750 && straight.wordGapMs <= 1350)

        // 3. Automatic keyer PARIS timing (5–30 WPM)
        #expect(MorseAutomaticTiming.unitDurationMs(wpm: 5) == 240.0)
        #expect(MorseAutomaticTiming.unitDurationMs(wpm: 15) == 80.0)
        #expect(MorseAutomaticTiming.unitDurationMs(wpm: 30) == 40.0)
        #expect(MorseAutomaticTiming.elementDurationMs(.dot, wpm: 20) == 60.0)
        #expect(MorseAutomaticTiming.elementDurationMs(.dash, wpm: 20) == 180.0)

        // 4. Settings persistence & clamping for .morse role
        let suiteName = "volley.morse.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let kbd = try #require(KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1, primaryUsage: 6,
            product: "CW Keyer KB", manufacturer: "Volley",
            vendorID: 0x258A, productID: 0x002A, locationID: 0x140000,
            serial: "", transport: "USB", isBuiltIn: false
        ))

        let settings = VolleySettings(defaults: defaults)
        settings.setKeyboardRole(.morse, for: kbd)
        settings.updateMorseConfig(for: kbd) { cfg in
            cfg.mode = .straight
            cfg.straightKey = MorseKeyBinding(keyCode: 18, hidUsage: 0x1E, modifierRawValue: 0, keyDisplayName: "1")
            cfg.sidetoneFrequencyHz = 850
            cfg.dotKey = MorseKeyBinding(keyCode: 18, hidUsage: 0x1E, modifierRawValue: 0, keyDisplayName: "1")
            cfg.dashKey = MorseKeyBinding(keyCode: 19, hidUsage: 0x1F, modifierRawValue: 0, keyDisplayName: "2")
            cfg.speedWPM = 20
        }

        let reloaded = VolleySettings(defaults: defaults)
        #expect(reloaded.keyboardRole(for: kbd) == .morse)
        #expect(reloaded.hasAnyMorseKeyboard)
        let cfg = reloaded.morseConfig(for: kbd)
        #expect(cfg.mode == .straight)
        #expect(cfg.straightKey?.matches(keyCode: 18, hidUsage: 0x1E, modifiers: []) == true)
        #expect(cfg.sidetoneFrequencyHz == 850)
        #expect(cfg.dotKey?.matches(keyCode: 18, hidUsage: 0x1E, modifiers: []) == true)
        #expect(cfg.dashKey?.matches(keyCode: 19, hidUsage: 0x1F, modifiers: []) == true)
        #expect(cfg.speedWPM == 20)

        // Bounds clamping: sidetone 300...2000 Hz, speed 5...30 WPM
        reloaded.updateMorseConfig(for: kbd) { c in
            c.sidetoneFrequencyHz = 5000
            c.speedWPM = 100
        }
        #expect(reloaded.morseConfig(for: kbd).sidetoneFrequencyHz == 2000)
        #expect(reloaded.morseConfig(for: kbd).speedWPM == 30)
    }

    @Test func testMacroInsertText255LimitAndUnicodeEmojiChunking() throws {
        // 1. 255-character clamping respects Swift Character (extended grapheme cluster) boundaries
        let mixedUnit = "你😀👨‍👩‍👧‍👦👍🏽🇨🇳★→∑" // 8 extended grapheme clusters
        let longText = String(repeating: mixedUnit, count: 40) // 320 characters
        #expect(longText.count == 320)

        let clamped = KeyboardMacro.clampedInsertText(longText)
        #expect(clamped.count == KeyboardMacro.maxInsertTextLength)
        #expect(clamped == String(longText.prefix(255)))

        // KeyboardMacro initializer & Codable round-trip both enforce 255 characters and preserve all Unicode/Emoji
        let macro = KeyboardMacro(
            keyCode: 18,
            keyDisplayName: "1",
            actionType: .insertText,
            outputText: longText
        )
        #expect(macro.outputText.count == 255)
        let encoded = try JSONEncoder().encode(macro)
        let decoded = try JSONDecoder().decode(KeyboardMacro.self, from: encoded)
        #expect(decoded.outputText == clamped)

        // 2. Grapheme-preserving UTF-16 chunking never splits surrogate pairs or ZWJ emojis and round-trips exactly
        let chunks = MacroExecutionManager.utf16ChunksPreservingGraphemes(from: clamped)
        #expect(!chunks.isEmpty)
        var reconstructed = ""
        for chunk in chunks {
            #expect(chunk.count >= 1 && chunk.count <= 20)
            // Every chunk must decode as valid standalone UTF-16 (no orphaned lead/trail surrogate)
            let piece = String(decoding: chunk, as: UTF16.self)
            #expect(!piece.contains("\u{FFFD}"))
            reconstructed += piece
        }
        #expect(reconstructed == clamped)

        // Also check specific boundary where a 2-unit emoji sits right across a 16-unit boundary
        let boundaryTest = "123456789012345😀👨‍👩‍👧‍👦🚀❤️🇨🇳"
        let boundaryChunks = MacroExecutionManager.utf16ChunksPreservingGraphemes(from: boundaryTest, maxUTF16UnitsPerChunk: 16)
        #expect(boundaryChunks.count >= 2)
        for chunk in boundaryChunks {
            #expect(chunk.count <= 20)
            let piece = String(decoding: chunk, as: UTF16.self)
            #expect(!piece.contains("\u{FFFD}"))
        }
        let rebuilt = boundaryChunks.map { String(decoding: $0, as: UTF16.self) }.joined()
        #expect(rebuilt == boundaryTest)

        // 3. Editing an existing macro updates it in place (including rebinding its key without duplicates)
        let suiteName = "volley.macro.edit.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let kbd = try #require(KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1, primaryUsage: 6,
            product: "Macro KB", manufacturer: "Volley",
            vendorID: 0x258A, productID: 0x002A, locationID: 0x140000,
            serial: "", transport: "USB", isBuiltIn: false
        ))
        let settings = VolleySettings(defaults: defaults)
        settings.setKeyboardRole(.macro, for: kbd)

        let m1 = KeyboardMacro(keyCode: 89, hidUsage: 0x5F, modifierRawValue: 0, keyDisplayName: "小键盘 7", actionType: .insertText, outputText: "旧文本")
        let m2 = KeyboardMacro(keyCode: 91, hidUsage: 0x60, modifierRawValue: 0, keyDisplayName: "小键盘 8", actionType: .insertText, outputText: "另一条")
        settings.addOrUpdateMacro(m1, for: kbd)
        settings.addOrUpdateMacro(m2, for: kbd)
        #expect(settings.macros(forDeviceID: kbd.id).count == 2)

        // Edit m1: change trigger key to 小键盘 9 (92) and content to emoji text
        var editedM1 = m1
        editedM1.keyCode = 92
        editedM1.hidUsage = 0x61
        editedM1.keyDisplayName = "小键盘 9"
        editedM1.outputText = "新文本🚀😀"
        settings.addOrUpdateMacro(editedM1, for: kbd)

        let updatedMacros = settings.macros(forDeviceID: kbd.id)
        #expect(updatedMacros.count == 2)
        #expect(updatedMacros[0].id == m1.id)
        #expect(updatedMacros[0].keyCode == 92)
        #expect(updatedMacros[0].outputText == "新文本🚀😀")
        // Old trigger key 89 no longer matches
        #expect(settings.matchingMacro(forDeviceID: kbd.id, keyCode: 89, hidUsage: 0x5F, modifiers: []) == nil)
        #expect(settings.matchingMacro(forDeviceID: kbd.id, keyCode: 92, hidUsage: 0x61, modifiers: [])?.outputText == "新文本🚀😀")
    }

    @Test func testEnglishDeveloperLexiconPacksAndCodePrediction() throws {
        let suiteName = "volley.enlex.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let predictor = EnglishWordPredictor(wordListContent: "system\nsystems\nselect\nselected\npublic\nprint\narray\n")
        let manager = EnglishLexiconManager(defaults: defaults)
        manager.attach(predictor: predictor)

        // 1. All 10 built-in developer/technical packs exist and have substantial terms
        #expect(manager.builtInPacks.count == 10)
        #expect(manager.builtInPacks.allSatisfy { $0.entryCount >= 50 })

        // 2. SQL pack: uppercase & lowercase smart casing + multi-word SQL phrases
        manager.setEnabled("en_sql", enabled: true)
        let upperSQL = predictor.predictions(forPrefix: "SEL", limit: 5, useUserMemory: false)
        #expect(upperSQL.first?.word == "SELECT * FROM")
        #expect(upperSQL.first?.completionSuffix == "ECT * FROM")

        let lowerSQL = predictor.predictions(forPrefix: "sel", limit: 5, useUserMemory: false)
        #expect(lowerSQL.first?.word == "select * from")
        #expect(lowerSQL.first?.completionSuffix == "ect * from")

        // 3. Linux pack: systemctl boosted above generic "system", hyphenated prefix `ssh-` matches `ssh-keygen`
        manager.setEnabled("en_linux", enabled: true)
        let sysPreds = predictor.predictions(forPrefix: "sys", limit: 5, useUserMemory: false)
        #expect(sysPreds.first?.word == "systemctl")
        #expect(predictor.hasDomainPrefixMatch(for: "ssh-"))
        let sshPreds = predictor.predictions(forPrefix: "ssh-", limit: 5, useUserMemory: false)
        #expect(sshPreds.contains(where: { $0.word == "ssh-keygen" && $0.completionSuffix == "keygen" }))

        // 4. Java, Python, Rust, Go, C++ keywords & dot/colon/dunder prefixes
        manager.setEnabled("en_java", enabled: true)
        manager.setEnabled("en_python", enabled: true)
        manager.setEnabled("en_rust", enabled: true)
        manager.setEnabled("en_go", enabled: true)
        manager.setEnabled("en_cpp", enabled: true)

        #expect(predictor.predictions(forPrefix: "Arr", limit: 5, useUserMemory: false).first?.word == "ArrayList")
        #expect(predictor.hasDomainPrefixMatch(for: "System."))
        #expect(predictor.predictions(forPrefix: "System.", limit: 5, useUserMemory: false).contains(where: { $0.word == "System.out.println" }))
        #expect(predictor.predictions(forPrefix: "__in", limit: 5, useUserMemory: false).first?.word == "__init__")
        #expect(predictor.predictions(forPrefix: "unw", limit: 5, useUserMemory: false).contains(where: { $0.word == "unwrap_or_else" }))
        #expect(predictor.hasDomainPrefixMatch(for: "fmt."))
        #expect(predictor.predictions(forPrefix: "fmt.", limit: 5, useUserMemory: false).contains(where: { $0.word == "fmt.Println" }))
        #expect(predictor.hasDomainPrefixMatch(for: "std:"))
        #expect(predictor.predictions(forPrefix: "std:", limit: 5, useUserMemory: false).contains(where: { $0.word == "std::vector" }))

        // Normal prose dot does NOT trigger domain prefix continuation
        #expect(!predictor.hasDomainPrefixMatch(for: "hello."))

        // 5. Disabling packs removes domain terms immediately
        manager.disableAllBuiltIn()
        #expect(manager.activeTermCount == 0)
        #expect(!predictor.hasDomainPrefixMatch(for: "std:"))

        // 6. Custom English wordlist parser
        let customText = """
        # My custom Ruby/Elixir words
        defmodule
        SELECT * FROM users\t100
        docker compose logs -f
        defmodule
        """
        let parsedCustom = EnglishLexiconFileParser.parse(content: customText)
        #expect(parsedCustom == ["defmodule", "SELECT * FROM users", "docker compose logs -f"])
    }

    @Test func testBuiltInKeyboardCannotChangeRole() throws {
        let suiteName = "volley.builtin.lock.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let builtIn = try #require(KeyboardDeviceManager.buildFilteredDeviceInfo(
            primaryUsagePage: 1, primaryUsage: 6,
            product: "Apple Internal Keyboard / Trackpad", manufacturer: "Apple",
            vendorID: 0, productID: 0, locationID: 0x6F,
            serial: "", transport: "SPI", isBuiltIn: true
        ))
        #expect(builtIn.isBuiltIn)

        // Seed legacy persisted UserDefaults with built-in keyboard mistakenly assigned to .morse
        let badProfile = KeyboardAssignmentProfile(
            id: builtIn.id,
            lastKnownName: builtIn.displayName,
            vendorID: 0,
            productID: 0,
            role: .morse
        )
        let encoded = try JSONEncoder().encode([builtIn.id: badProfile])
        defaults.set(encoded, forKey: "volley.keyboardProfiles")

        // Reloading VolleySettings automatically restores built-in keyboard to default (.chinese)
        let settings = VolleySettings(defaults: defaults)
        #expect(settings.keyboardRole(for: builtIn) == .chinese)
        #expect(!settings.hasAnyMorseKeyboard)
        #expect(!settings.hasAnyMacroKeyboard)

        // Attempting to change built-in keyboard role is ignored
        settings.setKeyboardRole(.morse, for: builtIn)
        #expect(settings.keyboardRole(for: builtIn) == .chinese)
        settings.setKeyboardRole(.macro, for: builtIn)
        #expect(settings.keyboardRole(for: builtIn) == .chinese)
        settings.setKeyboardRole(.english, for: builtIn)
        #expect(settings.keyboardRole(for: builtIn) == .chinese)
    }

    @Test func testUnicodeSymbolCatalogCoverage() {
        for category in UnicodeSymbolCategoryID.allCases {
            let items = UnicodeSymbolCatalog.items(for: category)
            #expect(!items.isEmpty, "Category \(category.rawValue) should not be empty")
            #expect(Set(items).count == items.count, "Category \(category.rawValue) should be deduplicated")
        }

        let emojis = UnicodeSymbolCatalog.items(for: .emoji)
        #expect(emojis.contains("😀"))
        #expect(emojis.count >= 200)

        let flags = UnicodeSymbolCatalog.items(for: .flags)
        #expect(flags.contains("🇨🇳"))
        #expect(flags.contains("🇺🇸"))
        #expect(flags.contains("🏳️‍🌈"))
        #expect(flags.count >= 200)

        let symbols = UnicodeSymbolCatalog.items(for: .symbols)
        #expect(symbols.contains("★"))
        #expect(symbols.contains("⌘"))

        let math = UnicodeSymbolCatalog.items(for: .math)
        #expect(math.contains("∑"))
        #expect(math.contains("∞"))

        let numbers = UnicodeSymbolCatalog.items(for: .numbers)
        #expect(numbers.contains("①"))
        #expect(numbers.contains("Ⅰ"))

        let letters = UnicodeSymbolCatalog.items(for: .letters)
        #expect(letters.contains("ā"))
        #expect(letters.contains("α"))
    }

    @Test func testEnglishPanelTabsAndPrefixFiltering() throws {
        let suiteName = "volley.en.panel.tabs.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = EnglishLexiconManager(defaults: defaults)
        let tabs = manager.panelTabs()
        let shortTitles = tabs.map(\.shortTitle)
        #expect(shortTitles.contains("SQL"))
        #expect(shortTitles.contains("Linux"))
        #expect(shortTitles.contains("Java"))
        #expect(shortTitles.contains("Python"))
        #expect(shortTitles.contains("Rust"))

        let sqlSel = manager.terms(forPackID: "en_sql", matchingPrefix: "sel")
        #expect(!sqlSel.isEmpty)
        #expect(sqlSel[0].lowercased().hasPrefix("sel"))
        #expect(sqlSel.contains("ORDER BY"))
    }

    @Test func testTerminalAppDetector() {
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("com.apple.Terminal"))
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("com.googlecode.iterm2"))
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("dev.warp.Warp-Stable"))
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("com.mitchellh.ghostty"))
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("org.alacritty"))
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("net.kovidgoyal.kitty"))
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("com.github.wez.wezterm"))
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("com.termius-dmg.mac"))
        #expect(TerminalAppDetector.isTerminalBundleIdentifier("com.vandyke.SecureCRT"))

        #expect(!TerminalAppDetector.isTerminalBundleIdentifier("com.apple.Safari"))
        #expect(!TerminalAppDetector.isTerminalBundleIdentifier("com.apple.Notes"))
        #expect(!TerminalAppDetector.isTerminalBundleIdentifier("com.tencent.xinWeChat"))
        #expect(!TerminalAppDetector.isTerminalBundleIdentifier(nil))
        #expect(!TerminalAppDetector.isTerminalBundleIdentifier(""))

        // IDEs & code editors pass Tab through for indentation, Live Templates, and code completion
        #expect(TerminalAppDetector.isTabPassthroughBundleIdentifier("com.jetbrains.intellij"))
        #expect(TerminalAppDetector.isTabPassthroughBundleIdentifier("com.jetbrains.intellij.ce"))
        #expect(TerminalAppDetector.isTabPassthroughBundleIdentifier("com.jetbrains.pycharm"))
        #expect(TerminalAppDetector.isTabPassthroughBundleIdentifier("com.google.android.studio"))
        #expect(TerminalAppDetector.isTabPassthroughBundleIdentifier("com.apple.dt.Xcode"))
        #expect(TerminalAppDetector.isTabPassthroughBundleIdentifier("com.microsoft.VSCode"))
        #expect(TerminalAppDetector.isTabPassthroughBundleIdentifier("com.todesktop.230313mzl4w4u92"))
        #expect(!TerminalAppDetector.isTabPassthroughBundleIdentifier("com.apple.Safari"))
        #expect(!TerminalAppDetector.isTabPassthroughBundleIdentifier("com.apple.Notes"))
        #expect(!TerminalAppDetector.isTabPassthroughBundleIdentifier("com.google.antigravity"))
    }
}
