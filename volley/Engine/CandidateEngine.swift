//
//  CandidateEngine.swift
//  volley
//
//  Generates and ranks Hanzi candidates from parsed Shuangpin input (both sequential
//  and simultaneous chorded 并击 input), combining the system lexicon, dynamic user
//  frequency memory, multi-option chord disambiguation, and Viterbi sentence composition.
//

import Foundation

public nonisolated struct Candidate: Equatable, Sendable {
    public let text: String
    /// Canonical space-separated pinyin associated with this candidate (used for user frequency learning & preedit).
    public let pinyin: String
    /// Number of raw Shuangpin keys consumed when this candidate is committed.
    public let consumedKeyCount: Int
    /// Whether this candidate was produced by multi-word Viterbi composition.
    public let isSentenceComposition: Bool

    public init(
        text: String,
        pinyin: String = "",
        consumedKeyCount: Int,
        isSentenceComposition: Bool = false
    ) {
        self.text = text
        self.pinyin = pinyin
        self.consumedKeyCount = consumedKeyCount
        self.isSentenceComposition = isSentenceComposition
    }
}

public nonisolated final class CandidateEngine: @unchecked Sendable {
    private let db: LexiconDatabase
    public let userDatabase: UserLexiconDatabase?
    public let domainIndex: DomainLexiconIndex?

    // Corpus log-normalizers calibrated to rime-ice 8105 (~2.5e9) and base (~5e7) weight scales.
    private let logCorpusSingle: Double = log(2_500_000_000.0)
    private let logCorpusMulti: Double = log(50_000_000.0)

    public init(
        database: LexiconDatabase,
        userDatabase: UserLexiconDatabase? = nil,
        domainIndex: DomainLexiconIndex? = nil
    ) {
        self.db = database
        self.userDatabase = userDatabase
        self.domainIndex = domainIndex
    }

    @discardableResult
    public func recordCommit(
        pinyin: String,
        word: String,
        promoteToTop: Bool = false,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) -> UserLexiconUndoToken? {
        guard let userDatabase, !pinyin.isEmpty, !word.isEmpty else { return nil }
        return userDatabase.recordSelection(
            pinyin: pinyin,
            word: word,
            promoteToTop: promoteToTop,
            timestamp: timestamp
        )
    }

    public func revertCommit(_ token: UserLexiconUndoToken) {
        userDatabase?.revertSelection(token)
    }

    /// Generate ordered candidates for a raw sequential Shuangpin keystream.
    public func candidates(
        forRawInput rawInput: String,
        scheme: ShuangpinScheme = .microsoft,
        maxCount: Int = 80,
        useUserMemory: Bool = true,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> (parse: ShuangpinParseResult, candidates: [Candidate]) {
        let parse = Shuangpin.parse(rawInput, scheme: scheme)
        return candidates(forParse: parse, maxCount: maxCount, useUserMemory: useUserMemory, now: now)
    }

    /// Generate ordered candidates for a raw Quanpin (全拼) keystream.
    public func candidates(
        forQuanpin rawInput: String,
        maxCount: Int = 80,
        useUserMemory: Bool = true,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> (parse: ShuangpinParseResult, candidates: [Candidate]) {
        let parse = Quanpin.parse(rawInput)
        return candidates(forParse: parse, maxCount: maxCount, useUserMemory: useUserMemory, now: now)
    }

    /// Generate ordered candidates for a mixed sequential + chorded token stream.
    public func candidates(
        forTokens tokens: [InputToken],
        scheme: ShuangpinScheme = .microsoft,
        allowChordAutoReorder: Bool = true,
        maxCount: Int = 80,
        useUserMemory: Bool = true,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> (parse: ShuangpinParseResult, candidates: [Candidate]) {
        let parse = Shuangpin.parse(
            tokens: tokens,
            scheme: scheme,
            allowChordAutoReorder: allowChordAutoReorder
        )
        return candidates(forParse: parse, maxCount: maxCount, useUserMemory: useUserMemory, now: now)
    }

    public func candidates(
        forParse parse: ShuangpinParseResult,
        maxCount: Int = 80,
        useUserMemory: Bool = true,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> (parse: ShuangpinParseResult, candidates: [Candidate]) {
        guard !parse.rawInput.isEmpty else {
            return (parse, [])
        }

        let activeUserDB = useUserMemory ? userDatabase : nil
        var results: [Candidate] = []
        var seen = Set<String>()

        func appendUnique(_ candidate: Candidate) {
            guard !candidate.text.isEmpty, seen.insert(candidate.text).inserted else { return }
            results.append(candidate)
        }

        let completeSyllables = parse.completeSyllables
        let hasTrailingPartial = (parse.trailingPartialInitial != nil || parse.trailingPartialPrefix != nil)
        let totalRawLen = parse.rawInput.count

        // Case 1: Only a partial syllable typed (e.g. "n", "v", "zh", "zho")
        if completeSyllables.isEmpty {
            if let partial = parse.trailingPartialInitial {
                if let userMatches = activeUserDB?.prefixStemMatches(forStem: partial, limit: 10, now: now) {
                    for entry in userMatches where entry.syllableCount == 1 {
                        appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                    }
                }
                let matches = db.prefixStemMatches(forStem: partial, limit: maxCount)
                for entry in matches where entry.syllableCount == 1 {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }
            } else if let prefix = parse.trailingPartialPrefix {
                let matchingSyls = Quanpin.matchingSyllables(forPrefix: prefix)
                var userPool: [UserLexiconEntry] = []
                var sysPool: [LexiconEntry] = []
                for syl in matchingSyls {
                    if let u = activeUserDB?.exactMatches(forPinyin: syl, limit: 8, now: now) {
                        userPool.append(contentsOf: u)
                    }
                    sysPool.append(contentsOf: db.exactMatches(forPinyin: syl, limit: 15))
                }
                userPool.sort { $0.effectiveScore(now: now) > $1.effectiveScore(now: now) }
                sysPool.sort { $0.weight > $1.weight }
                for entry in userPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }
                for entry in sysPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }
            }
            return (parse, results)
        }

        // Gather leading contiguous valid complete syllables
        var validPrefixSyllables: [ShuangpinSyllable] = []
        for syl in completeSyllables {
            if syl.pinyinOptions.isEmpty {
                break
            }
            validPrefixSyllables.append(syl)
        }

        guard !validPrefixSyllables.isEmpty else {
            return (parse, results)
        }

        let allCompleteValid = (validPrefixSyllables.count == completeSyllables.count)
        let fullConsumedKeys = validPrefixSyllables.reduce(0) { $0 + $1.rawKeys.count }
        let hasChordAmbiguity = validPrefixSyllables.contains { $0.isChord && $0.pinyinOptions.count > 1 }

        // Case 2: Trailing partial initial OR multi-letter Quanpin prefix (e.g. "nih" or "zhonggu")
        if hasTrailingPartial, allCompleteValid {
            let prefixSequences = pinyinSequences(for: validPrefixSyllables, maxSequences: 8)
            let targetSyllableCount = validPrefixSyllables.count + 1

            if let trailingInit = parse.trailingPartialInitial {
                var userStemPool: [UserLexiconEntry] = []
                var domainStemPool: [LexiconEntry] = []
                var sysStemPool: [LexiconEntry] = []
                for seq in prefixSequences {
                    let stem = seq + " " + trailingInit
                    if let u = activeUserDB?.prefixStemMatches(forStem: stem, limit: 10, now: now) {
                        userStemPool.append(contentsOf: u.filter { $0.syllableCount == targetSyllableCount })
                    }
                    if let d = domainIndex?.prefixStemMatches(forStem: stem, limit: 10) {
                        domainStemPool.append(contentsOf: d.filter { $0.syllableCount == targetSyllableCount })
                    }
                    let s = db.prefixStemMatches(forStem: stem, limit: 20)
                    sysStemPool.append(contentsOf: s.filter { $0.syllableCount == targetSyllableCount })
                }
                userStemPool.sort { $0.effectiveScore(now: now) > $1.effectiveScore(now: now) }
                domainStemPool.sort { $0.weight > $1.weight }
                sysStemPool.sort { $0.weight > $1.weight }

                for entry in userStemPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }
                for entry in domainStemPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }
                for entry in sysStemPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }

                if validPrefixSyllables.count >= 2, results.isEmpty {
                    if let composed = composeSentence(syllables: validPrefixSyllables, userDB: activeUserDB, now: now) {
                        let partialChars = db.prefixStemMatches(forStem: trailingInit, limit: 1)
                        if let firstChar = partialChars.first, firstChar.syllableCount == 1 {
                            appendUnique(
                                Candidate(
                                    text: composed.word + firstChar.word,
                                    pinyin: composed.pinyin + " " + firstChar.pinyin,
                                    consumedKeyCount: totalRawLen,
                                    isSentenceComposition: true
                                )
                            )
                        }
                    }
                }
            } else if let trailingPrefix = parse.trailingPartialPrefix {
                let matchingSyls = Quanpin.matchingSyllables(forPrefix: trailingPrefix).prefix(8)
                var userPool: [UserLexiconEntry] = []
                var domainPool: [LexiconEntry] = []
                var sysPool: [LexiconEntry] = []
                for seq in prefixSequences.prefix(4) {
                    for syl in matchingSyls {
                        let fullKey = seq + " " + syl
                        if let u = activeUserDB?.exactMatches(forPinyin: fullKey, limit: 6, now: now) {
                            userPool.append(contentsOf: u)
                        }
                        if let d = domainIndex?.exactMatches(forPinyin: fullKey, limit: 6) {
                            domainPool.append(contentsOf: d)
                        }
                        sysPool.append(contentsOf: db.exactMatches(forPinyin: fullKey, limit: 10))
                    }
                }
                userPool.sort { $0.effectiveScore(now: now) > $1.effectiveScore(now: now) }
                domainPool.sort { $0.weight > $1.weight }
                sysPool.sort { $0.weight > $1.weight }
                for entry in userPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }
                for entry in domainPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }
                for entry in sysPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: totalRawLen))
                }
            }
        }

        // Case 3: Exact match for full sequence of valid complete syllables
        if validPrefixSyllables.count >= 2 {
            let allSequences = pinyinSequences(for: validPrefixSyllables, maxSequences: 16)

            if hasChordAmbiguity {
                // Evaluate ALL chord permutations and rank by user memory, then enabled domains, then corpus weight!
                var userPool: [UserLexiconEntry] = []
                var domainPool: [LexiconEntry] = []
                var sysPool: [LexiconEntry] = []
                for seq in allSequences {
                    if let u = activeUserDB?.exactMatches(forPinyin: seq, limit: 10, now: now) {
                        userPool.append(contentsOf: u)
                    }
                    if let d = domainIndex?.exactMatches(forPinyin: seq, limit: 10) {
                        domainPool.append(contentsOf: d)
                    }
                    sysPool.append(contentsOf: db.exactMatches(forPinyin: seq, limit: 20))
                }
                userPool.sort { $0.effectiveScore(now: now) > $1.effectiveScore(now: now) }
                domainPool.sort { $0.weight > $1.weight }
                sysPool.sort { $0.weight > $1.weight }

                for entry in userPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                }
                for entry in domainPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                }
                for entry in sysPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                }

                if let composed = composeSentence(syllables: validPrefixSyllables, userDB: activeUserDB, now: now) {
                    if userPool.isEmpty && domainPool.isEmpty && sysPool.isEmpty {
                        if !seen.contains(composed.word) {
                            seen.insert(composed.word)
                            let insertIndex = hasTrailingPartial ? results.count : 0
                            results.insert(
                                Candidate(
                                    text: composed.word,
                                    pinyin: composed.pinyin,
                                    consumedKeyCount: fullConsumedKeys,
                                    isSentenceComposition: true
                                ),
                                at: insertIndex
                            )
                        }
                    } else {
                        appendUnique(
                            Candidate(
                                text: composed.word,
                                pinyin: composed.pinyin,
                                consumedKeyCount: fullConsumedKeys,
                                isSentenceComposition: true
                            )
                        )
                    }
                }
            } else {
                // Standard sequential (non-chord) exact lookup
                let fullPinyin = allSequences[0]
                let userExactFull = activeUserDB?.exactMatches(forPinyin: fullPinyin, limit: 15, now: now) ?? []
                let domainExactFull = domainIndex?.exactMatches(forPinyin: fullPinyin, limit: 15) ?? []
                let exactFull = db.exactMatches(forPinyin: fullPinyin, limit: 30)

                for entry in userExactFull {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                }
                for entry in domainExactFull {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                }
                for entry in exactFull {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                }

                if let composed = composeSentence(syllables: validPrefixSyllables, userDB: activeUserDB, now: now) {
                    if userExactFull.isEmpty && domainExactFull.isEmpty && exactFull.isEmpty {
                        if !seen.contains(composed.word) {
                            seen.insert(composed.word)
                            let insertIndex = hasTrailingPartial ? results.count : 0
                            results.insert(
                                Candidate(
                                    text: composed.word,
                                    pinyin: composed.pinyin,
                                    consumedKeyCount: fullConsumedKeys,
                                    isSentenceComposition: true
                                ),
                                at: insertIndex
                            )
                        }
                    } else {
                        appendUnique(
                            Candidate(
                                text: composed.word,
                                pinyin: composed.pinyin,
                                consumedKeyCount: fullConsumedKeys,
                                isSentenceComposition: true
                            )
                        )
                    }
                }

                for altPinyin in allSequences.dropFirst() {
                    if let userAlt = activeUserDB?.exactMatches(forPinyin: altPinyin, limit: 5, now: now) {
                        for entry in userAlt {
                            appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                        }
                    }
                    if let domainAlt = domainIndex?.exactMatches(forPinyin: altPinyin, limit: 5) {
                        for entry in domainAlt {
                            appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                        }
                    }
                    for entry in db.exactMatches(forPinyin: altPinyin, limit: 10) {
                        appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: fullConsumedKeys))
                    }
                }
            }
        } else {
            // Single complete syllable
            let syl = validPrefixSyllables[0]
            let sylRawLen = syl.rawKeys.count
            var userSingleEntries: [UserLexiconEntry] = []
            for opt in syl.pinyinOptions {
                if let u = activeUserDB?.exactMatches(forPinyin: opt, limit: 12, now: now) {
                    userSingleEntries.append(contentsOf: u)
                }
            }
            userSingleEntries.sort { $0.effectiveScore(now: now) > $1.effectiveScore(now: now) }
            for entry in userSingleEntries {
                appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: sylRawLen))
            }

            if syl.isChord && syl.prioritizeByFrequency && syl.pinyinOptions.count > 1 {
                // Simultaneous chord: merge all decoded options sorted by corpus weight
                var mergedSys: [LexiconEntry] = []
                for opt in syl.pinyinOptions {
                    mergedSys.append(contentsOf: db.exactMatches(forPinyin: opt, limit: maxCount))
                }
                mergedSys.sort { $0.weight > $1.weight }
                for entry in mergedSys {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: sylRawLen))
                }
            } else {
                // Sequential or arrival-ordered: primary option first, then secondary options
                for opt in syl.pinyinOptions {
                    let limit = (opt == syl.pinyinOptions[0]) ? maxCount : 25
                    for entry in db.exactMatches(forPinyin: opt, limit: limit) {
                        appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: sylRawLen))
                    }
                }
            }
        }

        // Case 4: Shorter prefix phrase matches (for incremental commit)
        if validPrefixSyllables.count >= 2 {
            for len in stride(from: validPrefixSyllables.count - 1, through: 2, by: -1) {
                if results.count >= maxCount { break }
                let subSyllables = Array(validPrefixSyllables[0..<len])
                let subConsumedKeys = subSyllables.reduce(0) { $0 + $1.rawKeys.count }
                let subSeqs = pinyinSequences(for: subSyllables, maxSequences: 6)

                var userSubPool: [UserLexiconEntry] = []
                var domainSubPool: [LexiconEntry] = []
                var sysSubPool: [LexiconEntry] = []
                for subPinyin in subSeqs {
                    if let u = activeUserDB?.exactMatches(forPinyin: subPinyin, limit: 6, now: now) {
                        userSubPool.append(contentsOf: u)
                    }
                    if let d = domainIndex?.exactMatches(forPinyin: subPinyin, limit: 6) {
                        domainSubPool.append(contentsOf: d)
                    }
                    sysSubPool.append(contentsOf: db.exactMatches(forPinyin: subPinyin, limit: 10))
                }
                userSubPool.sort { $0.effectiveScore(now: now) > $1.effectiveScore(now: now) }
                domainSubPool.sort { $0.weight > $1.weight }
                sysSubPool.sort { $0.weight > $1.weight }

                for entry in userSubPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: subConsumedKeys))
                    if results.count >= maxCount { break }
                }
                for entry in domainSubPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: subConsumedKeys))
                    if results.count >= maxCount { break }
                }
                for entry in sysSubPool {
                    appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: subConsumedKeys))
                    if results.count >= maxCount { break }
                }
            }

            // First-syllable single characters at the end
            if results.count < maxCount {
                let firstSyl = validPrefixSyllables[0]
                let firstConsumedKeys = firstSyl.rawKeys.count
                for opt in firstSyl.pinyinOptions {
                    if let userFirst = activeUserDB?.exactMatches(forPinyin: opt, limit: 8, now: now) {
                        for entry in userFirst {
                            appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: firstConsumedKeys))
                            if results.count >= maxCount { break }
                        }
                    }
                    let singleMatches = db.exactMatches(forPinyin: opt, limit: maxCount - results.count)
                    for entry in singleMatches {
                        appendUnique(Candidate(text: entry.word, pinyin: entry.pinyin, consumedKeyCount: firstConsumedKeys))
                        if results.count >= maxCount { break }
                    }
                }
            }
        }

        if results.count > maxCount {
            results = Array(results.prefix(maxCount))
        }
        return (parse, results)
    }

    /// Viterbi dynamic programming decoder evaluating all chord pinyin options per syllable.
    private func composeSentence(
        syllables: [ShuangpinSyllable],
        userDB: UserLexiconDatabase?,
        now: TimeInterval
    ) -> (word: String, pinyin: String)? {
        let n = syllables.count
        guard n >= 2 else { return nil }

        let maxSpan = min(6, n)

        var bestScore = Array(repeating: -Double.infinity, count: n + 1)
        var bestPrev = Array(repeating: -1, count: n + 1)
        var bestWord = Array(repeating: "", count: n + 1)
        var bestPinyin = Array(repeating: "", count: n + 1)
        bestScore[0] = 0.0

        for i in 0..<n {
            guard bestScore[i].isFinite else { continue }
            let limitJ = min(n, i + maxSpan)
            for j in (i + 1)...limitJ {
                let spanLen = j - i
                let spanSyllables = Array(syllables[i..<j])
                let spanKeys = pinyinSequences(for: spanSyllables, maxSequences: 12)

                var spanBestWord: String?
                var spanBestPinyin: String = ""
                var spanBestLogProb: Double = -Double.infinity

                for key in spanKeys {
                    if let userTop = userDB?.exactMatches(forPinyin: key, limit: 1, now: now).first {
                        let userBoost = log(1.0 + userTop.effectiveScore(now: now) * 10.0)
                        let lp = (spanLen == 1 ? -4.5 : -2.5) + userBoost
                        if lp > spanBestLogProb {
                            spanBestLogProb = lp
                            spanBestWord = userTop.word
                            spanBestPinyin = key
                        }
                    } else if let domainTop = domainIndex?.exactMatches(forPinyin: key, limit: 1).first {
                        let lp = (spanLen == 1 ? -5.0 : -3.0)
                        if lp > spanBestLogProb {
                            spanBestLogProb = lp
                            spanBestWord = domainTop.word
                            spanBestPinyin = key
                        }
                    } else if let entry = db.exactMatches(forPinyin: key, limit: 1).first {
                        let lp: Double
                        if spanLen == 1 {
                            lp = log(Double(max(entry.weight, 1))) - logCorpusSingle
                        } else {
                            lp = log(Double(max(entry.weight, 1))) - logCorpusMulti
                        }
                        if lp > spanBestLogProb {
                            spanBestLogProb = lp
                            spanBestWord = entry.word
                            spanBestPinyin = key
                        }
                    }
                }

                guard let word = spanBestWord else { continue }
                let candidateScore = bestScore[i] + spanBestLogProb
                if candidateScore > bestScore[j] {
                    bestScore[j] = candidateScore
                    bestPrev[j] = i
                    bestWord[j] = word
                    bestPinyin[j] = spanBestPinyin
                }
            }
        }

        guard bestScore[n].isFinite else { return nil }
        var wordSegments: [String] = []
        var pinyinSegments: [String] = []
        var cursor = n
        while cursor > 0 {
            let prev = bestPrev[cursor]
            guard prev >= 0 else { return nil }
            wordSegments.append(bestWord[cursor])
            pinyinSegments.append(bestPinyin[cursor])
            cursor = prev
        }
        return (
            word: wordSegments.reversed().joined(),
            pinyin: pinyinSegments.reversed().joined(separator: " ")
        )
    }

    /// Generates up to `maxSequences` space-separated pinyin combinations from syllables with multiple options.
    private func pinyinSequences(for syllables: [ShuangpinSyllable], maxSequences: Int) -> [String] {
        var sequences: [[String]] = [[]]
        for syl in syllables {
            let opts = syl.pinyinOptions.isEmpty ? [syl.rawKeys] : syl.pinyinOptions
            var next: [[String]] = []
            for seq in sequences {
                for opt in opts {
                    next.append(seq + [opt])
                    if next.count >= maxSequences { break }
                }
                if next.count >= maxSequences { break }
            }
            sequences = next
        }
        return sequences.map { $0.joined(separator: " ") }
    }
}
