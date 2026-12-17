//
//  TerminalAppDetector.swift
//  volley
//
//  Detects whether the currently active macOS application is a terminal or SSH client
//  so Volley passes Tab straight through to shell completion (bash/zsh/fish/SSH Linux)
//  while keeping 1–9 selection and the expanded developer lexicon panel available.
//

import AppKit
import Foundation

public nonisolated final class TerminalAppDetector: @unchecked Sendable {
    public static let shared = TerminalAppDetector()

    private static let exactBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "net.sourceforge.iterm",
        "com.mitchellh.ghostty",
        "org.alacritty",
        "io.alacritty",
        "net.kovidgoyal.kitty",
        "com.github.wez.wezterm",
        "co.zeit.hyper",
        "org.tabby",
        "com.vandyke.securecrt",
        "com.lemonmojo.royaltsx.app",
        "com.panic.prompt",
        "com.panic.prompt3",
        "io.electerm.electerm",
        "com.windterm.windterm",
        "org.contourterminal.contour",
        "com.raphaelamorim.rio",
        "com.eltima.cmd1",
        "com.googlecode.macterm",
        "de.mowgli.xquartz",
        "org.xquartz.x11"
    ]

    private static let bundleIDPrefixes: [String] = [
        "dev.warp.warp",
        "com.googlecode.iterm2.",
        "com.termius",
        "com.vandyke.securecrt",
        "com.github.wez.wezterm",
        "com.mitchellh.ghostty"
    ]

    private let lock = NSLock()
    private var cachedFrontmostBundleID: String?

    private init() {
        let initial = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        lock.lock()
        cachedFrontmostBundleID = initial
        lock.unlock()

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            self?.updateCachedBundleID(bundleID)
        }
    }

    private func updateCachedBundleID(_ bundleID: String?) {
        lock.lock()
        cachedFrontmostBundleID = bundleID
        lock.unlock()
    }

    public func currentFrontmostBundleID(clientBundleID: String? = nil) -> String? {
        if let clientBundleID, !clientBundleID.isEmpty {
            return clientBundleID
        }
        lock.lock()
        let cached = cachedFrontmostBundleID
        lock.unlock()
        return cached
    }

    public func isFrontmostAppTerminal(clientBundleID: String? = nil) -> Bool {
        Self.isTerminalBundleIdentifier(currentFrontmostBundleID(clientBundleID: clientBundleID))
    }

    public static func isTerminalBundleIdentifier(_ bundleIdentifier: String?) -> Bool {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        if exactBundleIDs.contains(lower) {
            return true
        }
        for prefix in bundleIDPrefixes where lower.hasPrefix(prefix) {
            return true
        }
        return false
    }
}
