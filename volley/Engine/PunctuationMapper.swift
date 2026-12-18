//
//  PunctuationMapper.swift
//  volley
//
//  Maps ASCII punctuation keys to standard Simplified Chinese full-width punctuation.
//

import Foundation

public nonisolated final class PunctuationMapper {
    private var openDoubleQuote = true
    private var openSingleQuote = true

    public init() {}

    public func map(_ ascii: String) -> String? {
        switch ascii {
        case ",": return "，"
        case ".": return "。"
        case "?": return "？"
        case "!": return "！"
        case ":": return "："
        case ";": return "；"
        case "(": return "（"
        case ")": return "）"
        case "[": return "【"
        case "]": return "】"
        case "<": return "《"
        case ">": return "》"
        case "\\": return "、"
        case "^": return "……"
        case "_": return "——"
        case "$": return "¥"
        case "`": return "·"
        case "\"":
            let result = openDoubleQuote ? "“" : "”"
            openDoubleQuote.toggle()
            return result
        case "'":
            let result = openSingleQuote ? "‘" : "’"
            openSingleQuote.toggle()
            return result
        default:
            return nil
        }
    }

    public func resetQuotes() {
        openDoubleQuote = true
        openSingleQuote = true
    }
}
