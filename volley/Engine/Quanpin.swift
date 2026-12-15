//
//  Quanpin.swift
//  volley
//
//  Full Pinyin (全拼) dynamic programming syllable segmenter supporting
//  partial prefixes, apostrophe separators (e.g. xi'an), and `v` for `ü`.
//

import Foundation

public nonisolated enum Quanpin {
    /// Sorted list of all valid Mandarin syllables for fast prefix matching.
    private static let sortedSyllables: [String] = Shuangpin.validSyllables.sorted()

    /// Precomputed set of all non-empty proper prefixes of valid Mandarin syllables
    /// (e.g. "zh", "zho", "zhon", "sh", "shua", "n", "h", ...).
    private static let validPrefixes: Set<String> = {
        var set = Set<String>()
        for syl in Shuangpin.validSyllables {
            var prefix = ""
            for ch in syl {
                prefix.append(ch)
                set.insert(prefix)
            }
        }
        return set
    }()

    /// Returns valid complete syllables starting with the given partial prefix (e.g. "zho" -> ["zhong", "zhou"]).
    public static func matchingSyllables(forPrefix prefix: String) -> [String] {
        guard !prefix.isEmpty else { return [] }
        return sortedSyllables.filter { $0.hasPrefix(prefix) }
    }

    /// Segment a raw Quanpin string (e.g. "nihao", "zhongguo", "xi'an", "nih", "zho") into syllables.
    public static func parse(_ rawInput: String) -> ShuangpinParseResult {
        let lowered = rawInput.lowercased()
        guard !lowered.isEmpty else {
            return ShuangpinParseResult(rawInput: "", syllables: [])
        }

        // Split on explicit apostrophe `'` separators while preserving raw character counts
        var syllables: [ShuangpinSyllable] = []
        var chunk = ""
        var leadingApostrophes = ""

        func flushChunk(_ text: String, prefixApostrophes: String) {
            guard !text.isEmpty else {
                if !prefixApostrophes.isEmpty {
                    syllables.append(
                        ShuangpinSyllable(
                            rawKeys: prefixApostrophes,
                            pinyinOptions: [],
                            partialInitial: nil,
                            isComplete: false
                        )
                    )
                }
                return
            }
            var segs = segmentChunk(text)
            if !prefixApostrophes.isEmpty, let first = segs.first {
                segs[0] = ShuangpinSyllable(
                    rawKeys: prefixApostrophes + first.rawKeys,
                    pinyinOptions: first.pinyinOptions,
                    partialInitial: first.partialInitial,
                    partialPrefix: first.partialPrefix,
                    isComplete: first.isComplete
                )
            }
            syllables.append(contentsOf: segs)
        }

        for ch in lowered {
            if ch == "'" {
                if !chunk.isEmpty {
                    flushChunk(chunk, prefixApostrophes: leadingApostrophes)
                    chunk = ""
                    leadingApostrophes = "'"
                } else {
                    leadingApostrophes.append(ch)
                }
            } else {
                chunk.append(ch)
            }
        }
        if !chunk.isEmpty || !leadingApostrophes.isEmpty {
            flushChunk(chunk, prefixApostrophes: leadingApostrophes)
        }

        return ShuangpinParseResult(rawInput: lowered, syllables: syllables)
    }

    /// DP segmentation of a contiguous letter-only Quanpin string into minimum syllables,
    /// preferring complete valid syllables over incomplete prefixes.
    private static func segmentChunk(_ chunk: String) -> [ShuangpinSyllable] {
        let chars = Array(chunk)
        let n = chars.count
        guard n > 0 else { return [] }

        // Cost tuple: (invalidCount, partialCount, syllableCount) — lexicographically minimized
        struct Cost: Comparable {
            let invalidCount: Int
            let partialCount: Int
            let syllableCount: Int

            static func < (lhs: Cost, rhs: Cost) -> Bool {
                if lhs.invalidCount != rhs.invalidCount { return lhs.invalidCount < rhs.invalidCount }
                if lhs.partialCount != rhs.partialCount { return lhs.partialCount < rhs.partialCount }
                return lhs.syllableCount < rhs.syllableCount
            }
        }

        let maxInf = Cost(invalidCount: 1_000_000, partialCount: 1_000_000, syllableCount: 1_000_000)
        var dp = Array(repeating: maxInf, count: n + 1)
        var prev = Array(repeating: -1, count: n + 1)
        var stepKind = Array(repeating: 0, count: n + 1) // 0=complete, 1=partial, 2=invalid
        dp[0] = Cost(invalidCount: 0, partialCount: 0, syllableCount: 0)

        for i in 0..<n {
            guard dp[i] < maxInf else { continue }
            let maxLen = min(6, n - i)
            var matchedAny = false

            for len in stride(from: maxLen, through: 1, by: -1) {
                let slice = String(chars[i..<(i + len)])
                let j = i + len

                if Shuangpin.validSyllables.contains(slice) {
                    matchedAny = true
                    let cand = Cost(
                        invalidCount: dp[i].invalidCount,
                        partialCount: dp[i].partialCount,
                        syllableCount: dp[i].syllableCount + 1
                    )
                    if cand < dp[j] {
                        dp[j] = cand
                        prev[j] = i
                        stepKind[j] = 0
                    }
                } else if j == n && validPrefixes.contains(slice) {
                    // Only allow a partial prefix at the very end of the chunk (while user is still typing)
                    matchedAny = true
                    let cand = Cost(
                        invalidCount: dp[i].invalidCount,
                        partialCount: dp[i].partialCount + 1,
                        syllableCount: dp[i].syllableCount + 1
                    )
                    if cand < dp[j] {
                        dp[j] = cand
                        prev[j] = i
                        stepKind[j] = 1
                    }
                }
            }

            if !matchedAny {
                // Consume 1 unmatched char so segmentation always terminates gracefully
                let j = i + 1
                let cand = Cost(
                    invalidCount: dp[i].invalidCount + 1,
                    partialCount: dp[i].partialCount,
                    syllableCount: dp[i].syllableCount + 1
                )
                if cand < dp[j] {
                    dp[j] = cand
                    prev[j] = i
                    stepKind[j] = 2
                }
            }
        }

        // Backtrack segments
        var result: [ShuangpinSyllable] = []
        var cursor = n
        while cursor > 0 {
            let start = prev[cursor]
            guard start >= 0 else { break }
            let raw = String(chars[start..<cursor])
            let kind = stepKind[cursor]
            switch kind {
            case 0:
                result.append(
                    ShuangpinSyllable(
                        rawKeys: raw,
                        pinyinOptions: [raw],
                        partialInitial: nil,
                        partialPrefix: nil,
                        isComplete: true
                    )
                )
            case 1:
                let stemInit: String?
                if raw == "zh" || raw == "ch" || raw == "sh" {
                    stemInit = raw
                } else if raw.count == 1 {
                    stemInit = (raw == "a" || raw == "e" || raw == "o") ? "0" : raw
                } else {
                    stemInit = nil
                }
                result.append(
                    ShuangpinSyllable(
                        rawKeys: raw,
                        pinyinOptions: [],
                        partialInitial: stemInit,
                        partialPrefix: raw,
                        isComplete: false
                    )
                )
            default:
                result.append(
                    ShuangpinSyllable(
                        rawKeys: raw,
                        pinyinOptions: [],
                        partialInitial: nil,
                        partialPrefix: nil,
                        isComplete: false
                    )
                )
            }
            cursor = start
        }

        return result.reversed()
    }
}
