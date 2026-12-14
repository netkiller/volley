//
//  UserLexiconDatabase.swift
//  volley
//
//  Persistent writable SQLite user dictionary for dynamic frequency adjustment
//  and newly composed phrase learning.
//

import Foundation
import SQLite3

public nonisolated struct UserLexiconEntry: Equatable, Sendable {
    public let pinyin: String
    public let word: String
    public let useCount: Int
    public let lastUsedAt: TimeInterval
    public let syllableCount: Int

    /// Effective score combining usage count with a 14-day recency half-life.
    public func effectiveScore(now: TimeInterval = Date().timeIntervalSince1970) -> Double {
        let ageDays = max(0.0, (now - lastUsedAt) / 86_400.0)
        let decay = pow(0.5, ageDays / 14.0)
        return Double(useCount) * decay
    }
}

public nonisolated final class UserLexiconDatabase: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var upsertStmt: OpaquePointer?
    private var exactStmt: OpaquePointer?
    private var prefixStmt: OpaquePointer?
    private var countStmt: OpaquePointer?

    public let databasePath: String

    public static var defaultDatabaseURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("Volley", isDirectory: true)
            .appendingPathComponent("user_lexicon.sqlite")
    }

    public init?(path: String) {
        self.databasePath = path

        if path != ":memory:" {
            let dirURL = URL(fileURLWithPath: path).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return nil
        }
        self.db = handle

        sqlite3_exec(handle, "PRAGMA journal_mode = WAL;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA synchronous = NORMAL;", nil, nil, nil)

        let schemaSQL = """
        CREATE TABLE IF NOT EXISTS user_entries (
            pinyin TEXT NOT NULL,
            prefix_stem TEXT NOT NULL,
            word TEXT NOT NULL,
            use_count INTEGER NOT NULL DEFAULT 1,
            last_used_at REAL NOT NULL,
            syllable_count INTEGER NOT NULL,
            PRIMARY KEY (pinyin, word)
        );
        CREATE INDEX IF NOT EXISTS idx_user_pinyin ON user_entries(pinyin, use_count DESC, last_used_at DESC);
        CREATE INDEX IF NOT EXISTS idx_user_prefix_stem ON user_entries(prefix_stem, use_count DESC, last_used_at DESC);
        """
        guard sqlite3_exec(handle, schemaSQL, nil, nil, nil) == SQLITE_OK else {
            cleanup()
            return nil
        }

        let upsertSQL = """
        INSERT INTO user_entries (pinyin, prefix_stem, word, use_count, last_used_at, syllable_count)
        VALUES (?1, ?2, ?3, 1, ?4, ?5)
        ON CONFLICT(pinyin, word) DO UPDATE SET
            use_count = use_count + 1,
            last_used_at = excluded.last_used_at;
        """
        let exactSQL = """
        SELECT pinyin, word, use_count, last_used_at, syllable_count
        FROM user_entries
        WHERE pinyin = ?1
        ORDER BY last_used_at DESC
        LIMIT ?2;
        """
        let prefixSQL = """
        SELECT pinyin, word, use_count, last_used_at, syllable_count
        FROM user_entries
        WHERE prefix_stem = ?1
        ORDER BY last_used_at DESC
        LIMIT ?2;
        """
        let countSQL = "SELECT COUNT(*) FROM user_entries;"

        guard sqlite3_prepare_v2(handle, upsertSQL, -1, &upsertStmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(handle, exactSQL, -1, &exactStmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(handle, prefixSQL, -1, &prefixStmt, nil) == SQLITE_OK,
              sqlite3_prepare_v2(handle, countSQL, -1, &countStmt, nil) == SQLITE_OK else {
            cleanup()
            return nil
        }
    }

    deinit {
        cleanup()
    }

    private func cleanup() {
        if let upsertStmt { sqlite3_finalize(upsertStmt) }
        if let exactStmt { sqlite3_finalize(exactStmt) }
        if let prefixStmt { sqlite3_finalize(prefixStmt) }
        if let countStmt { sqlite3_finalize(countStmt) }
        if let db { sqlite3_close(db) }
        upsertStmt = nil
        exactStmt = nil
        prefixStmt = nil
        countStmt = nil
        db = nil
    }

    public static func makePrefixStem(forSyllables syllables: [String]) -> String {
        guard let last = syllables.last, !last.isEmpty else { return "" }
        let lastInit: String
        if last.hasPrefix("zh") || last.hasPrefix("ch") || last.hasPrefix("sh") {
            lastInit = String(last.prefix(2))
        } else if let first = last.first, first == "a" || first == "e" || first == "o" {
            lastInit = "0"
        } else {
            lastInit = String(last.prefix(1))
        }
        if syllables.count == 1 {
            return lastInit
        }
        return syllables.dropLast().joined(separator: " ") + " " + lastInit
    }

    /// Record a committed selection so it rises in future rankings.
    public func recordSelection(
        pinyin: String,
        word: String,
        timestamp: TimeInterval = Date().timeIntervalSince1970
    ) {
        let normalizedPinyin = pinyin
            .lowercased()
            .split(separator: " ")
            .map(String.init)
        guard !normalizedPinyin.isEmpty, !word.isEmpty else { return }
        // Avoid memorizing excessively long sentences (> 8 syllables)
        guard normalizedPinyin.count <= 8 else { return }

        let joinedPinyin = normalizedPinyin.joined(separator: " ")
        let prefixStem = Self.makePrefixStem(forSyllables: normalizedPinyin)
        let syllableCount = Int32(normalizedPinyin.count)

        lock.lock()
        defer { lock.unlock() }
        guard let stmt = upsertStmt else { return }

        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        _ = joinedPinyin.withCString { sqlite3_bind_text(stmt, 1, $0, -1, transient) }
        _ = prefixStem.withCString { sqlite3_bind_text(stmt, 2, $0, -1, transient) }
        _ = word.withCString { sqlite3_bind_text(stmt, 3, $0, -1, transient) }
        sqlite3_bind_double(stmt, 4, timestamp)
        sqlite3_bind_int(stmt, 5, syllableCount)

        sqlite3_step(stmt)
        sqlite3_reset(stmt)
    }

    public func exactMatches(
        forPinyin pinyin: String,
        limit: Int = 25,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [UserLexiconEntry] {
        guard !pinyin.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }

        let raw = runQuery(stmt: exactStmt, key: pinyin, limit: max(limit * 2, 40))
        return raw
            .sorted { lhs, rhs in
                let ls = lhs.effectiveScore(now: now)
                let rs = rhs.effectiveScore(now: now)
                if abs(ls - rs) > 1e-6 {
                    return ls > rs
                }
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            .prefix(limit)
            .map { $0 }
    }

    public func prefixStemMatches(
        forStem stem: String,
        limit: Int = 20,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [UserLexiconEntry] {
        guard !stem.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }

        let raw = runQuery(stmt: prefixStmt, key: stem, limit: max(limit * 2, 30))
        return raw
            .sorted { lhs, rhs in
                let ls = lhs.effectiveScore(now: now)
                let rs = rhs.effectiveScore(now: now)
                if abs(ls - rs) > 1e-6 {
                    return ls > rs
                }
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            .prefix(limit)
            .map { $0 }
    }

    public func totalEntryCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let stmt = countStmt else { return 0 }
        sqlite3_reset(stmt)
        defer { sqlite3_reset(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int64(stmt, 0))
        }
        return 0
    }

    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        sqlite3_exec(db, "DELETE FROM user_entries;", nil, nil, nil)
    }

    private func runQuery(stmt: OpaquePointer?, key: String, limit: Int) -> [UserLexiconEntry] {
        guard let stmt else { return [] }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = key.withCString { sqlite3_bind_text(stmt, 1, $0, -1, transient) }
        sqlite3_bind_int(stmt, 2, Int32(limit))

        var entries: [UserLexiconEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pyPtr = sqlite3_column_text(stmt, 0),
                  let wordPtr = sqlite3_column_text(stmt, 1) else {
                continue
            }
            let entry = UserLexiconEntry(
                pinyin: String(cString: pyPtr),
                word: String(cString: wordPtr),
                useCount: Int(sqlite3_column_int64(stmt, 2)),
                lastUsedAt: sqlite3_column_double(stmt, 3),
                syllableCount: Int(sqlite3_column_int(stmt, 4))
            )
            entries.append(entry)
        }
        sqlite3_reset(stmt)
        return entries
    }
}
