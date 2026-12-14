//
//  LexiconDatabase.swift
//  volley
//
//  Fast read-only SQLite wrapper for volley_dict.sqlite with prepared statements and in-memory caching.
//

import Foundation
import SQLite3

public nonisolated struct LexiconEntry: Equatable, Sendable {
    public let pinyin: String
    public let word: String
    public let weight: Int
    public let syllableCount: Int
}

public nonisolated final class LexiconDatabase: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var exactStmt: OpaquePointer?
    private var prefixStmt: OpaquePointer?

    private var exactCache: [String: [LexiconEntry]] = [:]
    private var prefixCache: [String: [LexiconEntry]] = [:]
    private let maxCacheEntries = 2048

    public init?(path: String) {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        self.db = handle

        sqlite3_exec(handle, "PRAGMA cache_size = -8000;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA mmap_size = 67108864;", nil, nil, nil)

        let exactSQL = "SELECT pinyin, word, weight, syllable_count FROM entries WHERE pinyin = ?1 ORDER BY weight DESC LIMIT ?2;"
        let prefixSQL = "SELECT pinyin, word, weight, syllable_count FROM entries WHERE prefix_stem = ?1 ORDER BY weight DESC LIMIT ?2;"

        guard sqlite3_prepare_v2(handle, exactSQL, -1, &exactStmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(handle, prefixSQL, -1, &prefixStmt, nil) == SQLITE_OK else {
            cleanup()
            return nil
        }
    }

    deinit {
        cleanup()
    }

    private func cleanup() {
        if let exactStmt { sqlite3_finalize(exactStmt) }
        if let prefixStmt { sqlite3_finalize(prefixStmt) }
        if let db { sqlite3_close(db) }
        exactStmt = nil
        prefixStmt = nil
        db = nil
    }

    public func exactMatches(forPinyin pinyin: String, limit: Int = 50) -> [LexiconEntry] {
        guard !pinyin.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }

        let cacheKey = "\(pinyin)#\(limit)"
        if let cached = exactCache[cacheKey] {
            return cached
        }

        let results = runQuery(stmt: exactStmt, key: pinyin, limit: limit)
        if exactCache.count >= maxCacheEntries {
            exactCache.removeAll(keepingCapacity: true)
        }
        exactCache[cacheKey] = results
        return results
    }

    public func prefixStemMatches(forStem stem: String, limit: Int = 30) -> [LexiconEntry] {
        guard !stem.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }

        let cacheKey = "\(stem)#\(limit)"
        if let cached = prefixCache[cacheKey] {
            return cached
        }

        let results = runQuery(stmt: prefixStmt, key: stem, limit: limit)
        if prefixCache.count >= maxCacheEntries {
            prefixCache.removeAll(keepingCapacity: true)
        }
        prefixCache[cacheKey] = results
        return results
    }

    private func runQuery(stmt: OpaquePointer?, key: String, limit: Int) -> [LexiconEntry] {
        guard let stmt else { return [] }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = key.withCString { cstr in
            sqlite3_bind_text(stmt, 1, cstr, -1, transient)
        }
        sqlite3_bind_int(stmt, 2, Int32(limit))

        var entries: [LexiconEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pyPtr = sqlite3_column_text(stmt, 0),
                  let textPtr = sqlite3_column_text(stmt, 1) else { continue }
            let pinyin = String(cString: pyPtr)
            let word = String(cString: textPtr)
            let weight = Int(sqlite3_column_int64(stmt, 2))
            let syllableCount = Int(sqlite3_column_int(stmt, 3))
            entries.append(LexiconEntry(pinyin: pinyin, word: word, weight: weight, syllableCount: syllableCount))
        }
        sqlite3_reset(stmt)
        return entries
    }
}
