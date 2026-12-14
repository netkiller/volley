//
//  AppDelegate.swift
//  volley
//
//  Application delegate for the Volley macOS Input Method server.
//

import AppKit
import InputMethodKit
import os

final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "App")
    var server: IMKServer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pre-warm the SQLite lexicon on launch so the first keystroke has zero latency
        _ = VolleyEngineProvider.shared
        Self.logger.info("Volley Input Method launched")
    }

    func applicationWillTerminate(_ notification: Notification) {
        CandidatePanelController.shared.hide()
        Self.logger.info("Volley Input Method terminating")
    }
}
