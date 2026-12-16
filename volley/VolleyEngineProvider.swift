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
    let systemDatabase: LexiconDatabase?
    let userDatabase: UserLexiconDatabase?
    let englishPredictor: EnglishWordPredictor?

    private init() {
        self.englishPredictor = EnglishWordPredictor(bundle: .main)
        if let en = self.englishPredictor {
            EnglishLexiconManager.shared.attach(predictor: en)
            Self.logger.info("Loaded English predictor with \(en.totalWordCount) base words and \(EnglishLexiconManager.shared.activeTermCount) domain terms")
        }

        let userDBPath = UserLexiconDatabase.defaultDatabaseURL.path
        let userDB = UserLexiconDatabase(path: userDBPath)
        self.userDatabase = userDB
        if userDB != nil {
            Self.logger.info("Opened user lexicon at \(userDBPath, privacy: .public)")
        } else {
            Self.logger.error("Failed to open user lexicon at \(userDBPath, privacy: .public)")
        }

        // Load enabled domain & custom lexicons into memory index before serving candidates
        let domainIndex = DomainLexiconManager.shared.index

        let bundle = Bundle.main
        if let dbURL = bundle.url(forResource: "volley_dict", withExtension: "sqlite")
            ?? bundle.url(forResource: "volley_dict", withExtension: "sqlite", subdirectory: "Resources") {
            if let db = LexiconDatabase(path: dbURL.path) {
                self.systemDatabase = db
                self.candidateEngine = CandidateEngine(
                    database: db,
                    userDatabase: userDB,
                    domainIndex: domainIndex
                )
                Self.logger.info("Loaded volley_dict.sqlite from \(dbURL.path, privacy: .public)")
            } else {
                Self.logger.error("Failed to open SQLite database at \(dbURL.path, privacy: .public)")
                self.systemDatabase = nil
                self.candidateEngine = nil
            }
        } else {
            Self.logger.error("Could not locate volley_dict.sqlite in app bundle resources")
            self.systemDatabase = nil
            self.candidateEngine = nil
        }
    }
}
