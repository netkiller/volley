//
//  CapsLockHIDRemapper.swift
//  volley
//
//  Remaps physical Caps Lock (HID usage 0x700000039) to Right Control (0x7000000E4) at the
//  macOS HID driver level while Volley is the active input source and Caps Lock is configured
//  for internal Chinese/English switching.
//
//  Why Right Control (kVK_RightControl = 62) instead of a function key (e.g. F20):
//  1. Apple Terminal.app and some custom views intercept F1..F20 before InputMethodKit and
//     translate them into VT100 escape sequences; modifier .flagsChanged events are always
//     delivered cleanly to IMKInputController without any terminal escape sequences or beeps.
//  2. MacBook built-in keyboards have no physical Right Control key, and standalone-tap
//     detection preserves Right Control + key shortcuts on external keyboards.
//  3. Because the remapping occurs inside IOHIDEventSystem before hardware Caps Lock activates,
//     the Caps Lock / 中/英 LED never lights up and macOS's floating blue ⇪ indicator never appears.
//  4. Works reliably without Accessibility or Input Monitoring permissions and automatically
//     restores the user's original UserKeyMapping when inactive or exiting.
//

import AppKit
import Carbon
import Combine
import Foundation
import os

final class CapsLockHIDRemapper {
    static let shared = CapsLockHIDRemapper()

    /// HID Usage Page 0x07 (Keyboard/Keypad) | Usage 0x39 (Caps Lock)
    nonisolated static let capsLockHIDUsage: UInt64 = 0x700000039
    /// HID Usage Page 0x07 (Keyboard/Keypad) | Usage 0xE4 (Right Control — modifier, safe in Terminal.app)
    nonisolated static let remappedHIDUsage: UInt64 = 0x7000000E4
    /// Legacy F20 target from an earlier build, stripped automatically if found stale in UserKeyMapping
    nonisolated private static let legacyF20HIDUsage: UInt64 = 0x70000006F
    /// macOS virtual key code for Right Control (kVK_RightControl = 0x3E = 62)
    nonisolated static let remappedKeyCode: UInt16 = UInt16(kVK_RightControl)

    private static let volleyBundleID = "cn.netkiller.inputmethod.volley"
    nonisolated private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "CapsLockRemap")

    nonisolated struct KeyMappingPair: Equatable, Sendable {
        let src: UInt64
        let dst: UInt64
    }

    /// Lock- and queue-protected background worker that owns all `hidutil` invocations.
    nonisolated private final class Worker: @unchecked Sendable {
        let workQueue = DispatchQueue(label: "cn.netkiller.volley.capslock-hid-remap", qos: .userInitiated)
        let stateLock = NSLock()
        var isRemapActive: Bool = false
        var baselineMappings: [KeyMappingPair] = []
        var hasCapturedBaseline: Bool = false
        var hasUserCustomCapsLockMapping: Bool = false
        var reapplyWorkItem: DispatchWorkItem?

        func readIsRemapActive() -> Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return isRemapActive
        }

        func activateAsync(forceReapply: Bool) {
            workQueue.async { [weak self] in
                guard let self else { return }
                self.stateLock.lock()
                let alreadyActive = self.isRemapActive
                let captured = self.hasCapturedBaseline
                var baseline = self.baselineMappings
                var userCustom = self.hasUserCustomCapsLockMapping
                self.stateLock.unlock()

                if alreadyActive && !forceReapply {
                    return
                }

                if !captured {
                    let current = Self.readCurrentMappings()
                    // Strip any stale Volley CapsLock mapping left behind by an abnormal exit or earlier build
                    let cleaned = current.filter {
                        !($0.src == CapsLockHIDRemapper.capsLockHIDUsage
                          && ($0.dst == CapsLockHIDRemapper.remappedHIDUsage
                              || $0.dst == CapsLockHIDRemapper.legacyF20HIDUsage))
                    }
                    userCustom = cleaned.contains(where: { $0.src == CapsLockHIDRemapper.capsLockHIDUsage })
                    baseline = cleaned

                    self.stateLock.lock()
                    self.baselineMappings = baseline
                    self.hasUserCustomCapsLockMapping = userCustom
                    self.hasCapturedBaseline = true
                    self.stateLock.unlock()
                }

                // Respect user's explicit System Settings / custom remap of Caps Lock (e.g. Caps Lock -> Control/Esc)
                if userCustom {
                    CapsLockHIDRemapper.logger.info("Detected existing user Caps Lock remap; skipping Volley HID remap")
                    return
                }

                let target = baseline + [
                    KeyMappingPair(
                        src: CapsLockHIDRemapper.capsLockHIDUsage,
                        dst: CapsLockHIDRemapper.remappedHIDUsage
                    )
                ]
                self.stateLock.lock()
                self.isRemapActive = true
                self.stateLock.unlock()
                if Self.applyMappings(target) {
                    CapsLockHIDRemapper.logger.info("Activated HID Caps Lock -> Right Control remap")
                } else {
                    self.stateLock.lock()
                    self.isRemapActive = false
                    self.stateLock.unlock()
                }
            }
        }

        func deactivateAsync() {
            workQueue.async { [weak self] in
                guard let self else { return }
                self.reapplyWorkItem?.cancel()
                self.reapplyWorkItem = nil

                self.stateLock.lock()
                let wasActive = self.isRemapActive
                let baseline = self.baselineMappings
                let userCustom = self.hasUserCustomCapsLockMapping
                self.isRemapActive = false
                self.hasCapturedBaseline = false
                self.stateLock.unlock()

                guard wasActive, !userCustom else { return }
                if Self.applyMappings(baseline) {
                    CapsLockHIDRemapper.logger.info("Restored HID UserKeyMapping (Volley inactive)")
                }
            }
        }

        func reapplyIfActive() {
            workQueue.async { [weak self] in
                guard let self else { return }
                self.reapplyWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.stateLock.lock()
                    let active = self.isRemapActive
                    let baseline = self.baselineMappings
                    let userCustom = self.hasUserCustomCapsLockMapping
                    self.stateLock.unlock()

                    guard active, !userCustom else { return }
                    let target = baseline + [
                        KeyMappingPair(
                            src: CapsLockHIDRemapper.capsLockHIDUsage,
                            dst: CapsLockHIDRemapper.remappedHIDUsage
                        )
                    ]
                    _ = Self.applyMappings(target)
                }
                self.reapplyWorkItem = work
                self.workQueue.asyncAfter(deadline: .now() + 0.15, execute: work)
            }
        }

        func restoreSynchronously() {
            workQueue.sync {
                reapplyWorkItem?.cancel()
                reapplyWorkItem = nil
                stateLock.lock()
                let wasActive = isRemapActive
                let baseline = baselineMappings
                let userCustom = hasUserCustomCapsLockMapping
                isRemapActive = false
                hasCapturedBaseline = false
                stateLock.unlock()

                if wasActive && !userCustom {
                    _ = Self.applyMappings(baseline)
                    CapsLockHIDRemapper.logger.info("Restored HID UserKeyMapping on exit")
                }
            }
        }

        private static func readCurrentMappings() -> [KeyMappingPair] {
            guard let output = runHidutil(["property", "--matching", "keyboard", "--get", "UserKeyMapping"]) else {
                return []
            }

            var pairs: [KeyMappingPair] = []
            var pendingSrc: UInt64?
            var pendingDst: UInt64?

            for rawLine in output.split(whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.contains("{") {
                    pendingSrc = nil
                    pendingDst = nil
                } else if line.contains("HIDKeyboardModifierMappingSrc") {
                    pendingSrc = parseMappingNumber(from: line)
                } else if line.contains("HIDKeyboardModifierMappingDst") {
                    pendingDst = parseMappingNumber(from: line)
                } else if line.contains("}") {
                    if let src = pendingSrc, let dst = pendingDst {
                        let pair = KeyMappingPair(src: src, dst: dst)
                        if !pairs.contains(pair) {
                            pairs.append(pair)
                        }
                    }
                    pendingSrc = nil
                    pendingDst = nil
                }
            }
            return pairs
        }

        private static func parseMappingNumber(from line: String) -> UInt64? {
            guard let eqIdx = line.firstIndex(of: "=") else { return nil }
            let rhs = line[line.index(after: eqIdx)...]
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t;\""))
            if rhs.lowercased().hasPrefix("0x") {
                return UInt64(rhs.dropFirst(2), radix: 16)
            }
            return UInt64(rhs)
        }

        @discardableResult
        private static func applyMappings(_ pairs: [KeyMappingPair]) -> Bool {
            let entries = pairs.map { pair in
                "{\"HIDKeyboardModifierMappingSrc\":\(pair.src),\"HIDKeyboardModifierMappingDst\":\(pair.dst)}"
            }.joined(separator: ",")
            let json = "{\"UserKeyMapping\":[\(entries)]}"
            return runHidutil(["property", "--matching", "keyboard", "--set", json]) != nil
        }

        private static func runHidutil(_ arguments: [String]) -> String? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
            process.arguments = arguments

            let stdoutPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
                let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    return nil
                }
                return String(data: data, encoding: .utf8)
            } catch {
                return nil
            }
        }
    }

    nonisolated private let worker = Worker()

    private var cancellables = Set<AnyCancellable>()
    private var distributedObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var isStarted: Bool = false

    /// Thread-safe indicator of whether the HID Caps Lock -> F20 remap is currently installed.
    nonisolated var isRemapActive: Bool {
        worker.readIsRemapActive()
    }

    private init() {}

    // MARK: - Lifecycle

    func start() {
        guard !isStarted else { return }
        isStarted = true

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.syncRemapState(forceReapply: false)
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reapplyIfActive()
        }

        VolleySettings.shared.$capsLockBehavior
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncRemapState(forceReapply: false)
            }
            .store(in: &cancellables)

        syncRemapState(forceReapply: false)
    }

    func onVolleyServerActivated() {
        guard VolleySettings.shared.capsLockBehavior != .systemDefault else {
            worker.deactivateAsync()
            return
        }
        // Clear hardware Caps Lock if it was already ON before switching into Volley
        _ = MacroExecutionManager.setSystemCapsLockState(false)
        worker.activateAsync(forceReapply: false)
    }

    func onVolleyServerDeactivated() {
        // If macOS entered secure password input or switched away from Volley, restore immediately
        if IsSecureEventInputEnabled() || !Self.isVolleySelectedInputSource() {
            worker.deactivateAsync()
        }
    }

    func syncRemapState(forceReapply: Bool) {
        let shouldEnable = VolleySettings.shared.capsLockBehavior != .systemDefault
            && !IsSecureEventInputEnabled()
            && Self.isVolleySelectedInputSource()
        if shouldEnable {
            _ = MacroExecutionManager.setSystemCapsLockState(false)
            worker.activateAsync(forceReapply: forceReapply)
        } else {
            worker.deactivateAsync()
        }
    }

    /// Re-applies the HID remap (debounced) when a new USB/Bluetooth keyboard attaches or after sleep.
    nonisolated func reapplyIfActive() {
        worker.reapplyIfActive()
    }

    /// Synchronously restores the original HID UserKeyMapping on app termination.
    func restoreSynchronously() {
        if let observer = distributedObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            distributedObserver = nil
        }
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
        cancellables.removeAll()
        isStarted = false
        worker.restoreSynchronously()
    }

    // MARK: - Input Source Check

    private static func isVolleySelectedInputSource() -> Bool {
        guard let src = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else {
            return false
        }
        guard let ptr = TISGetInputSourceProperty(src, kTISPropertyBundleID) else {
            return false
        }
        let bundleID = Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
        return bundleID == volleyBundleID
    }
}
