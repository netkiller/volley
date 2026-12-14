//
//  main.swift
//  volley
//
//  Entry point for the Volley InputMethodKit background server.
//

import AppKit
import InputMethodKit
import os

let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "Main")
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate

let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

if !isRunningTests {
    let bundle = Bundle.main
    let connectionName = (bundle.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String)
        ?? "cn.netkiller.inputmethod.volley_Connection"
    let bundleId = bundle.bundleIdentifier ?? "cn.netkiller.inputmethod.volley"

    if let server = IMKServer(name: connectionName, bundleIdentifier: bundleId) {
        delegate.server = server
        logger.info("IMKServer registered: connection=\(connectionName, privacy: .public), bundle=\(bundleId, privacy: .public)")
    } else {
        logger.error("Failed to create IMKServer for connection=\(connectionName, privacy: .public)")
    }
}

app.run()
