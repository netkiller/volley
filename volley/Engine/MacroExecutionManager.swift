//
//  MacroExecutionManager.swift
//  volley
//
//  Global macro interception (via CGEventTap when Accessibility is granted)
//  and execution engine supporting:
//    1. 输入文本 (insertText)
//    2. 功能键 (functionKey — virtual shortcuts & media/system keys)
//    3. 运行脚本 (runScript — /bin/zsh shell execution)
//

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Combine
import Foundation
import IOKit.hidsystem
import InputMethodKit
import os

struct MacroScriptResult: Equatable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

final class MacroExecutionManager: ObservableObject {
    static let shared = MacroExecutionManager()

    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "MacroExec")
    private static let syntheticEventMagic: Int64 = 0x564F_4C4C_4559_4D43 // "VOLLEYMC"
    private static let unicodePostQueue = DispatchQueue(label: "cn.netkiller.volley.macro.unicode", qos: .userInteractive)
    private static let nxDeviceLeftControlMask: UInt64 = 0x0000_0001
    private static let nxDeviceRightControlMask: UInt64 = 0x0000_2000

    @Published private(set) var hasAccessibilityPermission: Bool = false
    @Published private(set) var isEventTapActive: Bool = false
    @Published private(set) var lastExecutionStatus: String? = nil
    @Published private(set) var lastExecutionIsError: Bool = false

    private let dedupLock = NSLock()
    private var lastTriggerUptimeByMacroID: [UUID: UInt64] = [:]
    private var swallowedKeyCodes: Set<UInt16> = []
    private var activeMorseKeys: [UInt16: (role: MorseKeyRole, config: MorseKeyboardConfig)] = [:]

    /// Tracks a pressed standalone modifier key so tapping e.g. Right Option alone can trigger a macro,
    /// while holding it as part of a combo (Option+A) cancels standalone triggering.
    private var pendingStandaloneModifierKeyCode: UInt16? = nil
    private var pendingStandaloneModifierDeviceID: String? = nil
    private var pendingStandaloneModifierVendorID: Int = 0
    private var pendingStandaloneModifierProductID: Int = 0

    /// Tracks intercepted Caps Lock presses so hardware Caps Lock stays OFF (preventing macOS's
    /// floating blue upward-arrow Caps Lock indicator) without double-toggling on synthetic OFF events.
    private var lastInterceptedCapsLockUptimeNs: UInt64 = 0
    private var suppressCapsLockOffUntilNs: UInt64 = 0
    /// True while HID-remapped Caps Lock (Right Control, keyCode 62) was swallowed on keyDown,
    /// so overlapping keys (especially Space -> Control+Space!) have Right Control stripped cleanly.
    private var swallowedRemappedCapsLockDown: Bool = false
    /// Timestamp of the most recent physical keyboard event observed by the global HID tap.
    private(set) var lastKeyboardActivityTime: CFAbsoluteTime = 0

    private var eventTap: CFMachPort? = nil
    private var runLoopSource: CFRunLoopSource? = nil
    private var permissionRetryTimer: Timer? = nil
    private var lastPermissionCheckTime: CFAbsoluteTime = 0
    private var didLogAccessibilityInactive: Bool = false

    /// Optional callback registered by VolleyInputController to insert text into the active IMKTextInput client.
    var activeIMKTextInserter: ((String) -> Bool)? = nil

    /// Optional callback registered by VolleyInputController for direct (non-marked) English
    /// word prediction. Returns `true` when the keyDown (e.g. Tab/Esc/Up/Down while the prediction
    /// bar is visible) should be swallowed by the CGEventTap; returns `false` to pass through.
    var activeEnglishPredictionKeyDownHandler: ((UInt16, NSEvent.ModifierFlags) -> Bool)? = nil

    /// Optional callback registered by VolleyInputController to toggle Volley's internal
    /// Chinese/English mode when Caps Lock is intercepted before macOS activates hardware Caps Lock.
    var activeCapsLockInterceptHandler: (() -> Void)? = nil

    private init() {
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    // MARK: - Accessibility Permission & Lifecycle

    func start() {
        refreshPermissionAndTap()
        schedulePermissionRetryTimerIfNeeded()
    }

    func stop() {
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = nil
        teardownEventTap()
    }

    /// Lightweight throttled check called on IME activation so granting Accessibility activates CGEventTap immediately.
    func refreshPermissionAndTapIfNeeded() {
        guard !isEventTapActive else { return }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastPermissionCheckTime >= 2.0 else { return }
        lastPermissionCheckTime = now
        refreshPermissionAndTap()
    }

    private func schedulePermissionRetryTimerIfNeeded() {
        guard !isEventTapActive else {
            permissionRetryTimer?.invalidate()
            permissionRetryTimer = nil
            return
        }
        guard permissionRetryTimer == nil else { return }
        permissionRetryTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.isEventTapActive {
                self.permissionRetryTimer?.invalidate()
                self.permissionRetryTimer = nil
                return
            }
            if AXIsProcessTrusted() {
                self.refreshPermissionAndTap()
            }
        }
    }

    func refreshPermissionAndTap() {
        lastPermissionCheckTime = CFAbsoluteTimeGetCurrent()
        let trusted = AXIsProcessTrusted()
        DispatchQueue.main.async { [weak self] in
            if self?.hasAccessibilityPermission != trusted {
                self?.hasAccessibilityPermission = trusted
            }
        }

        if trusted {
            didLogAccessibilityInactive = false
            if eventTap == nil {
                setupEventTap()
            } else if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                let enabled = CGEvent.tapIsEnabled(tap: tap)
                DispatchQueue.main.async { [weak self] in
                    if self?.isEventTapActive != enabled {
                        self?.isEventTapActive = enabled
                    }
                }
            }
            if isEventTapActive {
                permissionRetryTimer?.invalidate()
                permissionRetryTimer = nil
            }
        } else {
            if !didLogAccessibilityInactive {
                didLogAccessibilityInactive = true
                Self.logger.warning("Accessibility (AXIsProcessTrusted) is FALSE — global macro CGEventTap inactive until granted")
            }
            teardownEventTap()
            schedulePermissionRetryTimerIfNeeded()
        }
    }

    @discardableResult
    func requestAccessibilityPermission() -> Bool {
        // Bring our Preferences window/app forward so macOS TCC treats this as an interactive
        // foreground request (important for LSUIElement InputMethodKit apps).
        NSApp.activate(ignoringOtherApps: true)

        // 1. Standard Accessibility TCC prompt API (kTCCServiceAccessibility)
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: kCFBooleanTrue!] as CFDictionary
        let axTrusted = AXIsProcessTrustedWithOptions(options)

        // 2. Also probe AXUIElement and active .defaultTap CGEventTap so HIServices & WindowServer
        //    register volley.app into System Settings -> Privacy & Security -> Accessibility
        //    even when AXIsProcessTrustedWithOptions alone returns silently without adding an entry.
        if !axTrusted {
            var focusedApp: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(
                AXUIElementCreateSystemWide(),
                kAXFocusedApplicationAttribute as CFString,
                &focusedApp
            )

            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            for location in [CGEventTapLocation.cgSessionEventTap, CGEventTapLocation.cghidEventTap] {
                if let probeTap = CGEvent.tapCreate(
                    tap: location,
                    place: .headInsertEventTap,
                    options: .defaultTap,
                    eventsOfInterest: mask,
                    callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
                    userInfo: nil
                ) {
                    CFMachPortInvalidate(probeTap)
                    break
                }
            }

            _ = CGRequestPostEventAccess()
        }

        let trusted = axTrusted || AXIsProcessTrusted()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hasAccessibilityPermission = trusted
            if trusted {
                self.didLogAccessibilityInactive = false
                self.permissionRetryTimer?.invalidate()
                self.permissionRetryTimer = nil
                self.setupEventTap()
            } else {
                // Wait briefly so tccd finishes writing the new Accessibility entry before System Settings reads it.
                self.schedulePermissionRetryTimerIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.openAccessibilitySettings()
                }
            }
        }
        return trusted
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - CGEventTap Setup

    private func setupEventTap() {
        teardownEventTap()

        // Include keyUp and NX_SYSDEFINED (rawValue 14) so macOS Brightness Down/Up events translated from
        // PC Scroll Lock (0x47 -> F14) and Pause (0x48 -> F15) are intercepted BEFORE BezelServices/WindowServer!
        let sysDefinedEventMask = CGEventMask(1) << 14
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | sysDefinedEventMask

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let manager = Unmanaged<MacroExecutionManager>.fromOpaque(userInfo).takeUnretainedValue()
            return manager.handleTapEvent(type: type, event: event)
        }

        // Prefer .cghidEventTap so we sit BEFORE WindowServer's brightness/system hotkey translation
        // (F14/ScrLk -> Brightness Down, F15/Pause -> Brightness Up). Fall back to .cgSessionEventTap if unavailable.
        let tapLocationName: String
        let createdTap: CFMachPort?
        if let hidTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) {
            createdTap = hidTap
            tapLocationName = "cghidEventTap"
        } else {
            createdTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: callback,
                userInfo: refcon
            )
            tapLocationName = "cgSessionEventTap"
        }

        guard let tap = createdTap else {
            Self.logger.warning("Failed to create CGEventTap (Accessibility permission may not be active yet)")
            DispatchQueue.main.async { [weak self] in
                self?.isEventTapActive = false
            }
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTap = tap
        runLoopSource = source
        DispatchQueue.main.async { [weak self] in
            self?.isEventTapActive = true
        }
        Self.logger.notice("Global macro \(tapLocationName, privacy: .public) activated")
    }

    private func teardownEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
        DispatchQueue.main.async { [weak self] in
            self?.isEventTapActive = false
        }
    }

    // MARK: - CGEventTap Callback

    private func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Never re-intercept synthetic events emitted by our own macro actions
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventMagic {
            return Unmanaged.passUnretained(event)
        }

        // Intercept NX_SYSDEFINED (type 14) media/brightness keys translated from PC ScrLk (F14) & Pause (F15)
        if type.rawValue == 14 {
            return handleSystemDefinedTapEvent(event)
        }

        if type == .keyDown || type == .flagsChanged {
            lastKeyboardActivityTime = CFAbsoluteTimeGetCurrent()
        }

        let rawKeyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let isInPreferencesWindow = SettingsWindowController.shared.isWindowKey

        // Intercept HID-remapped Caps Lock (Right Control, keyCode 62) BEFORE macOS WindowServer!
        // Without this, pressing Caps Lock overlapping Space by even 1ms sends Control+Space to
        // macOS Symbolic Hotkey #60 ("Select previous input source"), silently switching to ABC!
        if CapsLockHIDRemapper.shared.isRemapActive,
           VolleySettings.shared.capsLockBehavior != .systemDefault,
           !(isInPreferencesWindow && SettingsWindowController.shared.shouldSwallowEventsForScan),
           let capsHandler = activeCapsLockInterceptHandler {
            let rawFlags = event.flags.rawValue
            let rightCtrlDown = (rawFlags & Self.nxDeviceRightControlMask) != 0
            let leftCtrlDown = (rawFlags & Self.nxDeviceLeftControlMask) != 0

            if type == .flagsChanged && rawKeyCode == CapsLockHIDRemapper.remappedKeyCode {
                let isFromMacroKeyboard: Bool
                if !isInPreferencesWindow && VolleySettings.shared.hasAnyMacroKeyboard {
                    let km = KeyboardDeviceManager.shared
                    let connected = km.connectedKeyboards
                    let connectedIDs = Set(connected.map(\.id))
                    if let src = km.resolveKeyboardSource(forKeyCode: rawKeyCode, isRepeat: false) {
                        isFromMacroKeyboard = VolleySettings.shared.keyboardRole(
                            forDeviceID: src.deviceID,
                            vendorID: src.vendorID,
                            productID: src.productID,
                            connectedIDs: connectedIDs
                        ) == .macro
                    } else {
                        isFromMacroKeyboard = false
                    }
                } else {
                    isFromMacroKeyboard = false
                }

                if !isFromMacroKeyboard {
                    let otherMods = event.flags.intersection([.maskCommand, .maskAlternate, .maskShift])
                    if rightCtrlDown && !leftCtrlDown && otherMods.isEmpty {
                        let now = DispatchTime.now().uptimeNanoseconds
                        if now >= lastInterceptedCapsLockUptimeNs,
                           (now - lastInterceptedCapsLockUptimeNs) < 80_000_000 {
                            swallowedRemappedCapsLockDown = true
                            return nil
                        }
                        lastInterceptedCapsLockUptimeNs = now
                        swallowedRemappedCapsLockDown = true
                        DispatchQueue.main.async {
                            capsHandler()
                        }
                        return nil
                    } else if !rightCtrlDown && swallowedRemappedCapsLockDown {
                        swallowedRemappedCapsLockDown = false
                        return nil
                    }
                }
            } else {
                if !rightCtrlDown {
                    swallowedRemappedCapsLockDown = false
                } else if !leftCtrlDown && (swallowedRemappedCapsLockDown || rawKeyCode == UInt16(kVK_Space)) {
                    // Strip Right Control bits so overlapping CapsLock+Space / CapsLock+letter
                    // never triggers macOS Control+Space (ABC switch) or Ctrl+letter shortcuts!
                    let cleaned = rawFlags & ~(CGEventFlags.maskControl.rawValue | Self.nxDeviceRightControlMask)
                    event.flags = CGEventFlags(rawValue: cleaned)
                }
            }
        } else {
            swallowedRemappedCapsLockDown = false
        }
        // macOS maps PC Scroll Lock (0x47 -> F14/107) and Pause (0x48 -> F15/113) to Brightness Down (145)
        // and Brightness Up (144) on many keyboard configs; normalize them so matching & swallowing work uniformly.
        let keyCode: UInt16
        let isBrightnessVirtualKey: Bool
        switch rawKeyCode {
        case 145: // Apple Brightness Down virtual key -> F14 / ScrLk
            keyCode = UInt16(kVK_F14)
            isBrightnessVirtualKey = true
        case 144: // Apple Brightness Up virtual key -> F15 / Pause
            keyCode = UInt16(kVK_F15)
            isBrightnessVirtualKey = true
        case UInt16(kVK_F14), UInt16(kVK_F15):
            keyCode = rawKeyCode
            isBrightnessVirtualKey = true
        default:
            keyCode = rawKeyCode
            isBrightnessVirtualKey = false
        }

        // Swallow matching keyUp for any keyDown we previously swallowed (macro or Morse key)
        if type == .keyUp {
            if let morseActive = activeMorseKeys.removeValue(forKey: rawKeyCode)
                ?? activeMorseKeys.removeValue(forKey: keyCode) {
                MorseKeyerManager.shared.handleKeyUp(role: morseActive.role, config: morseActive.config)
                return nil
            }
            if swallowedKeyCodes.remove(rawKeyCode) != nil || swallowedKeyCodes.remove(keyCode) != nil {
                return nil
            }
            if SettingsWindowController.shared.isWindowKey && SettingsWindowController.shared.shouldSwallowEventsForScan {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        // Fallback: intercept native Caps Lock (⇪, keyCode 57) if HID remap is not active for a device.
        if type == .flagsChanged,
           keyCode == UInt16(kVK_CapsLock),
           !(isInPreferencesWindow && SettingsWindowController.shared.shouldSwallowEventsForScan),
           VolleySettings.shared.capsLockBehavior != .systemDefault,
           let capsHandler = activeCapsLockInterceptHandler {
            let isFromMacroKeyboard: Bool
            if !isInPreferencesWindow && VolleySettings.shared.hasAnyMacroKeyboard {
                let km = KeyboardDeviceManager.shared
                let connected = km.connectedKeyboards
                let connectedIDs = Set(connected.map(\.id))
                if let src = km.resolveKeyboardSource(forKeyCode: keyCode, isRepeat: false) {
                    isFromMacroKeyboard = VolleySettings.shared.keyboardRole(
                        forDeviceID: src.deviceID,
                        vendorID: src.vendorID,
                        productID: src.productID,
                        connectedIDs: connectedIDs
                    ) == .macro
                } else {
                    isFromMacroKeyboard = false
                }
            } else {
                isFromMacroKeyboard = false
            }

            if !isFromMacroKeyboard {
                let now = DispatchTime.now().uptimeNanoseconds
                let capsNowOn = event.flags.contains(.maskAlphaShift)
                if capsNowOn {
                    // Debounce switch bounce (80ms)
                    if now >= lastInterceptedCapsLockUptimeNs,
                       (now - lastInterceptedCapsLockUptimeNs) < 80_000_000 {
                        _ = Self.setSystemCapsLockState(false)
                        return nil
                    }
                    lastInterceptedCapsLockUptimeNs = now
                    suppressCapsLockOffUntilNs = now &+ 450_000_000
                    if Self.setSystemCapsLockState(false) {
                        DispatchQueue.main.async {
                            capsHandler()
                        }
                        return nil
                    }
                } else if now <= suppressCapsLockOffUntilNs {
                    // Swallow the follow-up OFF flagsChanged emitted when we reset hardware Caps Lock
                    return nil
                }
            }
        }

        if isInPreferencesWindow {
            pendingStandaloneModifierKeyCode = nil
            if type == .keyDown,
               SettingsWindowController.shared.shouldSwallowEventsForScan,
               KeyboardDeviceManager.shared.hasInputMonitoringPermission {
                let mods = Self.nsModifiers(from: event.flags)
                if !(mods == [.command] && keyCode == UInt16(kVK_ANSI_Q)) {
                    swallowedKeyCodes.insert(rawKeyCode)
                    swallowedKeyCodes.insert(keyCode)

                    // Safety net: if a key (such as DEL / ForwardDelete) is swallowed here during active scanning
                    // and IOHIDManager did not already complete the scan within 35ms, complete it from this CGEvent.
                    if SettingsWindowController.shared.isScanningMacro && !HIDKeyMapping.isModifierKeyCode(keyCode) {
                        let capturedKeyCode = keyCode
                        let capturedMods = mods
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.035) {
                            SettingsWindowController.shared.completeMacroScanFromTapBackupIfStillScanning(
                                keyCode: capturedKeyCode,
                                modifiers: capturedMods
                            )
                        }
                    }
                    return nil
                }
            }
            // Allow live Morse key testing on Preferences window when not editing a TextField
            if !VolleySettings.shared.hasAnyMorseKeyboard || SettingsWindowController.shared.isEditingTextInPreferences {
                return Unmanaged.passUnretained(event)
            }
        }

        // Direct (non-marked) English prediction key interception: runs even when no macro/Morse
        // keyboard is configured, so Tab/Esc/Up/Down work reliably in Terminal, browsers, and IDEs.
        if type == .keyDown, let englishPredHandler = activeEnglishPredictionKeyDownHandler {
            let isFromMacroOrMorseKeyboard: Bool
            if !isInPreferencesWindow && (VolleySettings.shared.hasAnyMacroKeyboard || VolleySettings.shared.hasAnyMorseKeyboard) {
                let km = KeyboardDeviceManager.shared
                let connected = km.connectedKeyboards
                let connectedIDs = Set(connected.map(\.id))
                let isRep = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                if let src = km.resolveKeyboardSource(forKeyCode: keyCode, isRepeat: isRep) {
                    let devRole = VolleySettings.shared.keyboardRole(
                        forDeviceID: src.deviceID,
                        vendorID: src.vendorID,
                        productID: src.productID,
                        connectedIDs: connectedIDs
                    )
                    isFromMacroOrMorseKeyboard = (devRole == .macro || devRole == .morse)
                } else {
                    isFromMacroOrMorseKeyboard = false
                }
            } else {
                isFromMacroOrMorseKeyboard = false
            }

            if !isFromMacroOrMorseKeyboard {
                let mods = Self.nsModifiers(from: event.flags)
                if englishPredHandler(keyCode, mods) {
                    swallowedKeyCodes.insert(rawKeyCode)
                    swallowedKeyCodes.insert(keyCode)
                    return nil
                }
            }
        }

        let settings = VolleySettings.shared
        guard settings.hasAnyMacroKeyboard || settings.hasAnyMorseKeyboard else {
            return Unmanaged.passUnretained(event)
        }

        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        // Swallow OS-synthesized autorepeat for held Morse keys immediately
        if type == .keyDown && (activeMorseKeys[rawKeyCode] != nil || activeMorseKeys[keyCode] != nil) {
            return nil
        }

        if type == .flagsChanged {
            if isInPreferencesWindow {
                return Unmanaged.passUnretained(event)
            }
            return handleFlagsChangedTapEvent(keyCode: keyCode, event: event, settings: settings)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        // Any regular keyDown cancels standalone modifier detection
        pendingStandaloneModifierKeyCode = nil

        let keyboardManager = KeyboardDeviceManager.shared
        let connected = keyboardManager.connectedKeyboards
        let connectedIDs = Set(connected.map(\.id))

        var source = keyboardManager.resolveKeyboardSource(forKeyCode: keyCode, isRepeat: isRepeat)
        if source == nil, connected.count == 1, let sole = connected.first {
            source = KeyboardDeviceManager.ResolvedKeyboardSource(
                deviceID: sole.id,
                vendorID: sole.vendorID,
                productID: sole.productID,
                hidUsage: HIDKeyMapping.hidUsage(forMacKeyCode: keyCode)
            )
        }

        guard let src = source else {
            return Unmanaged.passUnretained(event)
        }

        let role = settings.keyboardRole(
            forDeviceID: src.deviceID,
            vendorID: src.vendorID,
            productID: src.productID,
            connectedIDs: connectedIDs
        )

        let modifiers = Self.nsModifiers(from: event.flags)

        // MARK: Morse Code Keyboard Handling (手动键 / 自动键)
        if role == .morse {
            let morseConfig = settings.morseConfig(
                forDeviceID: src.deviceID,
                vendorID: src.vendorID,
                productID: src.productID,
                connectedIDs: connectedIDs
            )
            let matchedMorseRole: MorseKeyRole?
            switch morseConfig.mode {
            case .straight:
                if let straight = morseConfig.straightKey,
                   straight.matches(keyCode: keyCode, hidUsage: src.hidUsage, modifiers: modifiers) {
                    matchedMorseRole = .straight
                } else {
                    matchedMorseRole = nil
                }
            case .automatic:
                if let dot = morseConfig.dotKey,
                   dot.matches(keyCode: keyCode, hidUsage: src.hidUsage, modifiers: modifiers) {
                    matchedMorseRole = .dot
                } else if let dash = morseConfig.dashKey,
                          dash.matches(keyCode: keyCode, hidUsage: src.hidUsage, modifiers: modifiers) {
                    matchedMorseRole = .dash
                } else {
                    matchedMorseRole = nil
                }
            }

            if let morseRole = matchedMorseRole {
                if !isRepeat {
                    activeMorseKeys[rawKeyCode] = (morseRole, morseConfig)
                    MorseKeyerManager.shared.handleKeyDown(role: morseRole, config: morseConfig)
                }
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        // Skip macro execution inside Preferences window
        if isInPreferencesWindow {
            return Unmanaged.passUnretained(event)
        }

        guard role == .macro else {
            return Unmanaged.passUnretained(event)
        }

        if let macro = settings.matchingMacro(
            forDeviceID: src.deviceID,
            vendorID: src.vendorID,
            productID: src.productID,
            connectedIDs: connectedIDs,
            keyCode: keyCode,
            hidUsage: src.hidUsage,
            modifiers: modifiers
        ) {
            // Swallow key repeat without re-triggering
            if isRepeat {
                swallowedKeyCodes.insert(rawKeyCode)
                swallowedKeyCodes.insert(keyCode)
                return nil
            }

            // Dispatch macro execution asynchronously off the CGEventTap callback so IMK XPC or
            // CGEvent posting never stalls WindowServer's event tap.
            swallowedKeyCodes.insert(rawKeyCode)
            swallowedKeyCodes.insert(keyCode)
            DispatchQueue.main.async { [weak self] in
                self?.execute(macro: macro)
            }
            // Swallow original event so app shortcuts (e.g. Cmd+O Open dialog) and F14/F15 brightness do not also fire!
            return nil
        }

        // On a keyboard dedicated to Macro mode, prevent ScrLk (F14/145) & Pause (F15/144) from adjusting screen brightness
        if isBrightnessVirtualKey {
            swallowedKeyCodes.insert(rawKeyCode)
            swallowedKeyCodes.insert(keyCode)
            return nil
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleFlagsChangedTapEvent(
        keyCode: UInt16,
        event: CGEvent,
        settings: VolleySettings
    ) -> Unmanaged<CGEvent>? {
        guard HIDKeyMapping.isModifierKeyCode(keyCode),
              let flag = HIDKeyMapping.modifierFlag(forKeyCode: keyCode) else {
            return Unmanaged.passUnretained(event)
        }

        let modifiers = Self.nsModifiers(from: event.flags)
        let isPressed: Bool
        if flag == .capsLock {
            isPressed = event.flags.contains(.maskAlphaShift)
        } else if flag == .function {
            isPressed = event.flags.contains(.maskSecondaryFn)
        } else {
            isPressed = modifiers.contains(flag)
        }

        let keyboardManager = KeyboardDeviceManager.shared
        let connected = keyboardManager.connectedKeyboards
        let connectedIDs = Set(connected.map(\.id))

        if isPressed {
            var source = keyboardManager.resolveKeyboardSource(forKeyCode: keyCode, isRepeat: false)
            if source == nil, connected.count == 1, let sole = connected.first {
                source = KeyboardDeviceManager.ResolvedKeyboardSource(
                    deviceID: sole.id,
                    vendorID: sole.vendorID,
                    productID: sole.productID,
                    hidUsage: HIDKeyMapping.hidUsage(forMacKeyCode: keyCode)
                )
            }
            if let src = source,
               settings.keyboardRole(forDeviceID: src.deviceID, vendorID: src.vendorID, productID: src.productID, connectedIDs: connectedIDs) == .macro {
                pendingStandaloneModifierKeyCode = keyCode
                pendingStandaloneModifierDeviceID = src.deviceID
                pendingStandaloneModifierVendorID = src.vendorID
                pendingStandaloneModifierProductID = src.productID
            } else {
                pendingStandaloneModifierKeyCode = nil
            }
        } else if pendingStandaloneModifierKeyCode == keyCode,
                  let devID = pendingStandaloneModifierDeviceID {
            let vid = pendingStandaloneModifierVendorID
            let pid = pendingStandaloneModifierProductID
            pendingStandaloneModifierKeyCode = nil
            pendingStandaloneModifierDeviceID = nil

            if let macro = settings.matchingMacro(
                forDeviceID: devID,
                vendorID: vid,
                productID: pid,
                connectedIDs: connectedIDs,
                keyCode: keyCode,
                hidUsage: HIDKeyMapping.hidUsage(forMacKeyCode: keyCode),
                modifiers: []
            ) {
                DispatchQueue.main.async { [weak self] in
                    self?.execute(macro: macro)
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    /// Intercepts macOS NX_SYSDEFINED (subtype 8) auxiliary key events such as Brightness Down (3)
    /// and Brightness Up (2), which macOS generates from PC Scroll Lock (0x47 -> F14) and Pause (0x48 -> F15).
    private func handleSystemDefinedTapEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }

        let data1 = nsEvent.data1
        let nxKeyType = (data1 & 0xFFFF_0000) >> 16
        let keyState = (data1 & 0x0000_FF00) >> 8
        let isKeyDown = (keyState == 0x0A)
        let isKeyUp = (keyState == 0x0B)
        let isRepeat = (data1 & 0x1) != 0

        guard isKeyDown || isKeyUp else {
            return Unmanaged.passUnretained(event)
        }

        // Map macOS Brightness Down (3) / Brightness Up (2) to F14 (ScrLk 0x47) / F15 (Pause 0x48)
        let mappedKeyCode: UInt16
        let expectedHIDUsage: UInt32
        switch nxKeyType {
        case 3: // NX_KEYTYPE_BRIGHTNESS_DOWN <- Scroll Lock (0x47) / F14
            mappedKeyCode = UInt16(kVK_F14)
            expectedHIDUsage = 0x47
        case 2: // NX_KEYTYPE_BRIGHTNESS_UP <- Pause (0x48) / F15
            mappedKeyCode = UInt16(kVK_F15)
            expectedHIDUsage = 0x48
        default:
            return Unmanaged.passUnretained(event)
        }

        // While scanning a macro key (or within 600ms after HID scan completed) in Preferences,
        // swallow Brightness Down/Up so ScrLk/Pause never dim/brighten the screen!
        if SettingsWindowController.shared.isWindowKey && SettingsWindowController.shared.shouldSwallowEventsForScan {
            return nil
        }

        let settings = VolleySettings.shared
        guard settings.hasAnyMacroKeyboard else {
            return Unmanaged.passUnretained(event)
        }

        let keyboardManager = KeyboardDeviceManager.shared
        let connected = keyboardManager.connectedKeyboards
        let connectedIDs = Set(connected.map(\.id))

        var source = keyboardManager.resolveKeyboardSource(forKeyCode: mappedKeyCode, isRepeat: isRepeat || isKeyUp)
        if source == nil, connected.count == 1, let sole = connected.first {
            source = KeyboardDeviceManager.ResolvedKeyboardSource(
                deviceID: sole.id,
                vendorID: sole.vendorID,
                productID: sole.productID,
                hidUsage: expectedHIDUsage
            )
        }

        guard let src = source else {
            return Unmanaged.passUnretained(event)
        }

        let role = settings.keyboardRole(
            forDeviceID: src.deviceID,
            vendorID: src.vendorID,
            productID: src.productID,
            connectedIDs: connectedIDs
        )
        guard role == .macro else {
            return Unmanaged.passUnretained(event)
        }

        let modifiers = Self.nsModifiers(from: event.flags)
        if let macro = settings.matchingMacro(
            forDeviceID: src.deviceID,
            vendorID: src.vendorID,
            productID: src.productID,
            connectedIDs: connectedIDs,
            keyCode: mappedKeyCode,
            hidUsage: src.hidUsage ?? expectedHIDUsage,
            modifiers: modifiers
        ) {
            if isKeyDown && !isRepeat {
                DispatchQueue.main.async { [weak self] in
                    self?.execute(macro: macro)
                }
            }
        }
        // Always swallow ScrLk/Pause brightness events coming from a macro-mode keyboard!
        return nil
    }

    // MARK: - Macro Execution

    /// Executes a macro action with short-window deduplication so fallback paths never fire twice.
    @discardableResult
    func execute(macro: KeyboardMacro, directTextInserter: ((String) -> Void)? = nil, bypassDedup: Bool = false) -> Bool {
        if !bypassDedup && !markTriggerIfNotDuplicate(macroID: macro.id) {
            return false
        }

        switch macro.actionType {
        case .insertText:
            executeInsertText(macro.outputText, directTextInserter: directTextInserter)
            return true

        case .functionKey:
            if macro.isCustomFunctionKey, let customCode = macro.customFunctionKeyCode {
                let flags = Self.cgFlags(from: NSEvent.ModifierFlags(rawValue: macro.customFunctionModifierRawValue))
                executeVirtualKey(keyCode: CGKeyCode(customCode), flags: flags)
                publishStatus("已触发自定义按键：\(macro.formattedCustomFunctionKey)", isError: false)
                return true
            }
            if let fnKey = macro.resolvedFunctionKey {
                executeFunctionKey(fnKey)
                publishStatus("已触发功能键：\(fnKey.displayTitle)", isError: false)
                return true
            }
            return false

        case .runScript:
            executeShellScript(macro.scriptCommand)
            return true
        }
    }

    private func markTriggerIfNotDuplicate(macroID: UUID) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        let dedupWindowNs: UInt64 = 120_000_000 // 120ms

        dedupLock.lock()
        defer { dedupLock.unlock() }

        if let prev = lastTriggerUptimeByMacroID[macroID], now >= prev, (now - prev) < dedupWindowNs {
            return false
        }
        lastTriggerUptimeByMacroID[macroID] = now
        return true
    }

    // MARK: - Action 1: 输入文本

    private func executeInsertText(_ rawText: String, directTextInserter: ((String) -> Void)?) {
        let text = KeyboardMacro.clampedInsertText(rawText)
        guard !text.isEmpty else { return }

        let statusPreview = text.count > 32 ? "\(text.prefix(32))…" : text

        if let directTextInserter {
            directTextInserter(text)
            publishStatus("已输入文本：\(statusPreview)", isError: false)
            return
        }

        let work = { [weak self] in
            if let inserter = self?.activeIMKTextInserter, inserter(text) {
                self?.publishStatus("已输入文本：\(statusPreview)", isError: false)
                return
            }
            Self.postUnicodeTextViaCGEvent(text)
            self?.publishStatus("已输入文本：\(statusPreview)", isError: false)
        }

        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func insertTextViaUnicodeCGEvent(_ text: String) {
        Self.postUnicodeTextViaCGEvent(text)
    }

    /// Splits a Unicode string into UTF-16 chunks suitable for `CGEvent.keyboardSetUnicodeString`
    /// (max 20 UTF-16 code units per event), never splitting extended grapheme clusters
    /// (emoji, ZWJ sequences, skin-tone modifiers, flags) or UTF-16 surrogate pairs.
    static func utf16ChunksPreservingGraphemes(
        from text: String,
        maxUTF16UnitsPerChunk: Int = 16
    ) -> [[UniChar]] {
        let hardLimit = 20
        let softLimit = max(2, min(maxUTF16UnitsPerChunk, hardLimit))
        var chunks: [[UniChar]] = []
        var current: [UniChar] = []
        current.reserveCapacity(softLimit)

        for char in text {
            let units = Array(String(char).utf16)
            guard !units.isEmpty else { continue }

            if units.count <= softLimit {
                if current.count + units.count > softLimit {
                    if !current.isEmpty {
                        chunks.append(current)
                        current.removeAll(keepingCapacity: true)
                    }
                }
                current.append(contentsOf: units)
            } else if units.count <= hardLimit {
                // Keep a single complex emoji (17..20 UTF-16 units) intact in its own event
                if !current.isEmpty {
                    chunks.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                chunks.append(units)
            } else {
                // Extremely rare >20-unit grapheme: split along Unicode.Scalar boundaries so surrogate pairs stay intact
                if !current.isEmpty {
                    chunks.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                var scalarChunk: [UniChar] = []
                for scalar in String(char).unicodeScalars {
                    let sUnits = Array(scalar.utf16)
                    if scalarChunk.count + sUnits.count > hardLimit && !scalarChunk.isEmpty {
                        chunks.append(scalarChunk)
                        scalarChunk.removeAll(keepingCapacity: true)
                    }
                    scalarChunk.append(contentsOf: sUnits)
                }
                if !scalarChunk.isEmpty {
                    chunks.append(scalarChunk)
                }
            }
        }

        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private static func postUnicodeTextViaCGEvent(_ text: String) {
        let chunks = utf16ChunksPreservingGraphemes(from: text)
        guard !chunks.isEmpty else { return }

        unicodePostQueue.async {
            let source = CGEventSource(stateID: .hidSystemState)
            for (index, chunk) in chunks.enumerated() {
                if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                    // Clear modifier flags so held macro trigger keys (e.g. ⌘/⌥/⌃) do not hijack Unicode insertion
                    down.flags = []
                    up.flags = []
                    down.setIntegerValueField(.eventSourceUserData, value: syntheticEventMagic)
                    up.setIntegerValueField(.eventSourceUserData, value: syntheticEventMagic)
                    chunk.withUnsafeBufferPointer { buf in
                        if let base = buf.baseAddress {
                            down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                            up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                        }
                    }
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
                if chunks.count > 1 && index + 1 < chunks.count {
                    // Brief spacing preserves strict ordering across apps for multi-chunk 255-char texts
                    usleep(2_000)
                }
            }
        }
    }

    // MARK: - Action 2: 功能键

    private static func cgFlags(from modifiers: NSEvent.ModifierFlags) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.function) { flags.insert(.maskSecondaryFn) }
        return flags
    }

    private func executeVirtualKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        DispatchQueue.main.async {
            let source = CGEventSource(stateID: .hidSystemState)
            if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                down.flags = flags
                up.flags = flags
                down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMagic)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    private func executeFunctionKey(_ functionKey: MacroFunctionKey) {
        switch functionKey.synthesisAction {
        case let .virtualKey(keyCode, flags):
            executeVirtualKey(keyCode: keyCode, flags: flags)

        case let .systemMediaKey(nxKeyType):
            DispatchQueue.main.async {
                Self.postSystemMediaKey(nxKeyType: nxKeyType, keyDown: true)
                Self.postSystemMediaKey(nxKeyType: nxKeyType, keyDown: false)
            }
        }
    }

    private static func postSystemMediaKey(nxKeyType: Int32, keyDown: Bool) {
        let flags = NSEvent.ModifierFlags(rawValue: keyDown ? 0x0a00 : 0x0b00)
        let data1 = (Int(nxKeyType) << 16) | ((keyDown ? 0x0a : 0x0b) << 8)
        guard let nsEvent = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        ), let cgEvent = nsEvent.cgEvent else {
            return
        }
        cgEvent.setIntegerValueField(.eventSourceUserData, value: syntheticEventMagic)
        cgEvent.post(tap: .cghidEventTap)
    }

    // MARK: - Action 3: 运行脚本

    func executeShellScript(_ script: String, completion: ((MacroScriptResult) -> Void)? = nil) {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.runZshScriptSynchronously(trimmed)
            if result.exitCode == 0 {
                Self.logger.info("Macro script succeeded: \(trimmed, privacy: .public)")
                self?.publishStatus("脚本已执行完成：\(trimmed)", isError: false)
            } else {
                let errText = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                Self.logger.error("Macro script exited with \(result.exitCode): \(errText, privacy: .public)")
                let msg = errText.isEmpty
                    ? "脚本执行失败（退出码 \(result.exitCode)）"
                    : "脚本执行失败（\(result.exitCode)）：\(errText)"
                self?.publishStatus(msg, isError: true)
            }
            if let completion {
                DispatchQueue.main.async {
                    completion(result)
                }
            }
        }
    }

    static func runZshScriptSynchronously(_ script: String) -> MacroScriptResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", script]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser

        var env = ProcessInfo.processInfo.environment
        let standardPaths = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existing = env["PATH"], !existing.isEmpty {
            env["PATH"] = "\(existing):\(standardPaths)"
        } else {
            env["PATH"] = standardPaths
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
            process.waitUntilExit()
            let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            return MacroScriptResult(
                exitCode: process.terminationStatus,
                stdout: String(data: outData, encoding: .utf8) ?? "",
                stderr: String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return MacroScriptResult(
                exitCode: -1,
                stdout: "",
                stderr: error.localizedDescription
            )
        }
    }

    // MARK: - Helpers

    /// Sets the macOS kernel/hardware Caps Lock modifier lock state via IOKit (`kIOHIDCapsLockState`).
    /// Used to keep hardware Caps Lock OFF when ⇪ is intercepted for Volley internal mode switching,
    /// eliminating macOS's floating blue upward-arrow Caps Lock indicator.
    @discardableResult
    static func setSystemCapsLockState(_ enabled: Bool) -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }

        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) == KERN_SUCCESS,
              connect != 0 else {
            return false
        }
        defer { IOServiceClose(connect) }

        return IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), enabled) == KERN_SUCCESS
    }

    private func publishStatus(_ message: String, isError: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.lastExecutionStatus = message
            self?.lastExecutionIsError = isError
        }
    }

    private static func nsModifiers(from flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        return result
    }
}
