//
//  VolleyEngineProvider.swift
//  volley
//
//  Shared lexicon, persistent user frequency database, and candidate engine loader.
//

import Foundation
import os

final class VolleyEngineProvider {
    static let shared = VolleyEngineProvider()
    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "Engine")

    let candidateEngine: CandidateEngine?
    let userDatabase: UserLexiconDatabase?

    private init() {
        let userDBPath = UserLexiconDatabase.defaultDatabaseURL.path
        let userDB = UserLexiconDatabase(path: userDBPath)
        self.userDatabase = userDB
        if userDB != nil {
            Self.logger.info("Opened user lexicon at \(userDBPath, privacy: .public)")
        } else {
            Self.logger.error("Failed to open user lexicon at \(userDBPath, privacy: .public)")
        }

        let bundle = Bundle.main
        if let dbURL = bundle.url(forResource: "volley_dict", withExtension: "sqlite")
            ?? bundle.url(forResource: "volley_dict", withExtension: "sqlite", subdirectory: "Resources") {
            if let db = LexiconDatabase(path: dbURL.path) {
                self.candidateEngine = CandidateEngine(database: db, userDatabase: userDB)
                Self.logger.info("Loaded volley_dict.sqlite from \(dbURL.path, privacy: .public)")
            } else {
                Self.logger.error("Failed to open SQLite database at \(dbURL.path, privacy: .public)")
                self.candidateEngine = nil
            }
        } else {
            Self.logger.error("Could not locate volley_dict.sqlite in app bundle resources")
            self.candidateEngine = nil
        }
    }
}
