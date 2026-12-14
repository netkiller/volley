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

    @Test func testMicrosoftShuangpinSingleSyllables() {
        // Common initials & finals
        #expect(MicrosoftShuangpin.decodePair("n", "i") == ["ni"])
        #expect(MicrosoftShuangpin.decodePair("h", "k") == ["hao"])
        #expect(MicrosoftShuangpin.decodePair("v", "s") == ["zhong"])
        #expect(MicrosoftShuangpin.decodePair("g", "o") == ["guo"])
        #expect(MicrosoftShuangpin.decodePair("u", "d") == ["shuang"])
        #expect(MicrosoftShuangpin.decodePair("p", "n") == ["pin"])
        #expect(MicrosoftShuangpin.decodePair("w", "z") == ["wei"])
        #expect(MicrosoftShuangpin.decodePair("r", "r") == ["ruan"])
        #expect(MicrosoftShuangpin.decodePair("u", "u") == ["shu"])
        #expect(MicrosoftShuangpin.decodePair("i", "i") == ["chi"])
        #expect(MicrosoftShuangpin.decodePair("v", "i") == ["zhi"])
        #expect(MicrosoftShuangpin.decodePair("x", "t") == ["xue"])
        #expect(MicrosoftShuangpin.decodePair("y", "t") == ["yue"])
        #expect(MicrosoftShuangpin.decodePair("k", "y") == ["kuai"])
        #expect(MicrosoftShuangpin.decodePair("d", "m") == ["dian"])
        #expect(MicrosoftShuangpin.decodePair("x", "x") == ["xie"])
        #expect(MicrosoftShuangpin.decodePair("x", "c") == ["xiao"])
        #expect(MicrosoftShuangpin.decodePair("q", "q") == ["qiu"])
        #expect(MicrosoftShuangpin.decodePair("j", "w") == ["jia"])
        #expect(MicrosoftShuangpin.decodePair("h", "w") == ["hua"])
        #expect(MicrosoftShuangpin.decodePair("d", "v") == ["dui"])
        #expect(MicrosoftShuangpin.decodePair("p", "g") == ["peng"])
        #expect(MicrosoftShuangpin.decodePair("y", "b") == ["you"])
        #expect(MicrosoftShuangpin.decodePair("i", "p") == ["chun"])
        #expect(MicrosoftShuangpin.decodePair("x", "s") == ["xiong"])

        // Microsoft Shuangpin hallmark: `;` -> `ing`
        #expect(MicrosoftShuangpin.decodePair("j", ";") == ["jing"])
        #expect(MicrosoftShuangpin.decodePair("p", ";") == ["ping"])
        #expect(MicrosoftShuangpin.decodePair("y", ";") == ["ying"])
        #expect(MicrosoftShuangpin.decodePair("b", ";") == ["bing"])

        // Zero-initial `o` rules
        #expect(MicrosoftShuangpin.decodePair("o", "a") == ["a"])
        #expect(MicrosoftShuangpin.decodePair("o", "o") == ["o"])
        #expect(MicrosoftShuangpin.decodePair("o", "e") == ["e"])
        #expect(MicrosoftShuangpin.decodePair("o", "l") == ["ai"])
        #expect(MicrosoftShuangpin.decodePair("o", "z") == ["ei"])
        #expect(MicrosoftShuangpin.decodePair("o", "k") == ["ao"])
        #expect(MicrosoftShuangpin.decodePair("o", "b") == ["ou"])
        #expect(MicrosoftShuangpin.decodePair("o", "j") == ["an"])
        #expect(MicrosoftShuangpin.decodePair("o", "f") == ["en"])
        #expect(MicrosoftShuangpin.decodePair("o", "h") == ["ang"])
        #expect(MicrosoftShuangpin.decodePair("o", "g") == ["eng"])
        #expect(MicrosoftShuangpin.decodePair("o", "r") == ["er"])

        // ü / üe compatibility and luo > lo ordering
        #expect(MicrosoftShuangpin.decodePair("n", "v").first == "nv")
        #expect(MicrosoftShuangpin.decodePair("l", "v").first == "lv")
        #expect(MicrosoftShuangpin.decodePair("n", "y") == ["nv"])
        #expect(MicrosoftShuangpin.decodePair("l", "y") == ["lv"])
        #expect(MicrosoftShuangpin.decodePair("n", "t") == ["nve"])
        #expect(MicrosoftShuangpin.decodePair("l", "t") == ["lve"])
        #expect(MicrosoftShuangpin.decodePair("l", "o") == ["luo", "lo"])
    }

    @Test func testContextualSemicolonDetection() {
        #expect(!MicrosoftShuangpin.canAcceptSemicolonAsFinal(currentRawInput: ""))
        #expect(!MicrosoftShuangpin.canAcceptSemicolonAsFinal(currentRawInput: "ni"))
        #expect(MicrosoftShuangpin.canAcceptSemicolonAsFinal(currentRawInput: "j"))
        #expect(MicrosoftShuangpin.canAcceptSemicolonAsFinal(currentRawInput: "bzj"))
        #expect(MicrosoftShuangpin.canAcceptSemicolonAsFinal(currentRawInput: "y"))
        #expect(!MicrosoftShuangpin.canAcceptSemicolonAsFinal(currentRawInput: "g"))
        #expect(!MicrosoftShuangpin.canAcceptSemicolonAsFinal(currentRawInput: "h"))
        #expect(!MicrosoftShuangpin.canAcceptSemicolonAsFinal(currentRawInput: "bzj;"))
    }

    @Test func testMultiSyllableParsing() {
        let parsed = MicrosoftShuangpin.parse("wzrrudpn")
        #expect(parsed.preeditText == "wei ruan shuang pin")
        #expect(parsed.allCompleteSyllablesValid)
        #expect(parsed.trailingPartialInitial == nil)

        let partial = MicrosoftShuangpin.parse("bzj")
        #expect(partial.preeditText == "bei j")
        #expect(partial.trailingPartialInitial == "j")

        let withIng = MicrosoftShuangpin.parse("bzj;")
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
}
