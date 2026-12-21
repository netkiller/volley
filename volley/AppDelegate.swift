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
    private var sigtermSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pre-warm the SQLite lexicon on launch so the first keystroke has zero latency
        _ = VolleyEngineProvider.shared
        // Automatically disable macOS's "Use Caps Lock to switch to ABC" if configured
        SystemCapsLockSwitchManager.disableIfConfigured()
        // Automatically disable macOS's "Automatically switch to a document's input source"
        // and actively keep Volley 速录 selected when opening new apps or switching windows
        SystemPerDocumentInputManager.disablePerDocumentSwitchIfConfigured()
        DefaultInputSourceKeeper.shared.start()
        // Remap Caps Lock -> F20 at HID level while Volley is active so hardware Caps Lock LED
        // and macOS's floating blue Caps Lock indicator never trigger
        CapsLockHIDRemapper.shared.start()
        // Start multi-keyboard HID discovery and per-device keystroke tracking
        KeyboardDeviceManager.shared.start()
        // Activate global macro event tap (when Accessibility is granted)
        MacroExecutionManager.shared.start()

        // Ensure bundled llama-server subprocess is cleanly terminated on SIGTERM (e.g. pkill volley)
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            CapsLockHIDRemapper.shared.restoreSynchronously()
            LocalLLMServerManager.shared.stop()
            NSApp.terminate(nil)
        }
        source.resume()
        self.sigtermSource = source

        Self.logger.info("Volley Input Method launched")
    }

    func applicationWillTerminate(_ notification: Notification) {
        CandidatePanelController.shared.hide()
        CompletionPanelController.shared.hide()
        EnglishPredictionPanelController.shared.hide()
        CapsLockHIDRemapper.shared.restoreSynchronously()
        DefaultInputSourceKeeper.shared.stop()
        KeyboardDeviceManager.shared.stop()
        MacroExecutionManager.shared.stop()
        MorseKeyerManager.shared.reset()
        MorseAudioSidetone.shared.stop()
        LocalLLMServerManager.shared.stop()
        Self.logger.info("Volley Input Method terminating")
    }
}
