//
//  TerminalAppDetector.swift
//  volley
//
//  Detects whether the currently active macOS application is a terminal, SSH client,
//  IDE, or code editor so Volley passes Tab straight through to shell completion,
//  IDE code completion, Live Templates, and indentation while keeping 1–9 selection
//  and the expanded developer lexicon panel available.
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

    private static let ideExactBundleIDs: Set<String> = [
        "com.apple.dt.xcode",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.exafunction.windsurf",
        "com.trae.app",
        "com.panic.nova",
        "com.barebones.bbedit",
        "org.gnu.emacs",
        "org.vim.macvim",
        "com.qvacua.vimr"
    ]

    private static let ideBundleIDPrefixes: [String] = [
        "com.jetbrains.",          // IntelliJ IDEA, PyCharm, WebStorm, GoLand, CLion, DataGrip, Rider, Fleet, etc.
        "com.google.android.studio",
        "com.apple.dt.xcode",
        "com.microsoft.vscode",
        "com.vscodium",
        "com.codeium.windsurf",
        "com.trae.",
        "com.google.antigravity",
        "dev.zed.zed",
        "com.sublimetext",
        "org.eclipse.",
        "org.netbeans."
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
        if let cached, !cached.isEmpty {
            return cached
        }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    public func isFrontmostAppTerminal(clientBundleID: String? = nil) -> Bool {
        if Self.isTerminalBundleIdentifier(clientBundleID) {
            return true
        }
        lock.lock()
        let cached = cachedFrontmostBundleID
        lock.unlock()
        if Self.isTerminalBundleIdentifier(cached) {
            return true
        }
        return Self.isTerminalBundleIdentifier(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    /// Returns `true` when the active app is a terminal / SSH client (always),
    /// or an IDE / code editor (only when `includeIDEs` is `true`).
    public func shouldPassThroughTab(clientBundleID: String? = nil, includeIDEs: Bool = false) -> Bool {
        if isFrontmostAppTerminal(clientBundleID: clientBundleID) {
            return true
        }
        guard includeIDEs else {
            return false
        }
        if Self.isIDEOrCodeEditorBundleIdentifier(clientBundleID) {
            return true
        }
        lock.lock()
        let cached = cachedFrontmostBundleID
        lock.unlock()
        if Self.isIDEOrCodeEditorBundleIdentifier(cached) {
            return true
        }
        return Self.isIDEOrCodeEditorBundleIdentifier(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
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

    public static func isIDEOrCodeEditorBundleIdentifier(_ bundleIdentifier: String?) -> Bool {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return false
        }
        let lower = raw.lowercased()
        if ideExactBundleIDs.contains(lower) {
            return true
        }
        for prefix in ideBundleIDPrefixes where lower.hasPrefix(prefix) {
            return true
        }
        return false
    }

    public static func isTabPassthroughBundleIdentifier(_ bundleIdentifier: String?) -> Bool {
        isTerminalBundleIdentifier(bundleIdentifier) || isIDEOrCodeEditorBundleIdentifier(bundleIdentifier)
    }
}
