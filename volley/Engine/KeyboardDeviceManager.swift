//
//  KeyboardDeviceManager.swift
//  volley
//
//  Discovers connected physical keyboards (via IOHIDManager + IORegistry fallback)
//  and tracks per-keyboard HID keystrokes on a dedicated CFRunLoop thread so
//  VolleyInputController can route each physical keyboard independently.
//

import AppKit
import Combine
import Foundation
import IOKit
import IOKit.hid
import os

struct KeyboardDeviceInfo: Identifiable, Equatable, Hashable {
    let id: String
    let productName: String
    let manufacturer: String
    let vendorID: Int
    let productID: Int
    let locationID: Int
    let serialNumber: String
    let transport: String
    let isBuiltIn: Bool
    /// Optional numeric suffix when two identical keyboards share the same display name.
    var duplicateIndex: Int? = nil

    var displayName: String {
        let base = productName.isEmpty ? "未知键盘" : productName
        if let idx = duplicateIndex {
            return "\(base) #\(idx)"
        }
        return base
    }

    var transportDisplayName: String {
        if isBuiltIn || transport.caseInsensitiveCompare("SPI") == .orderedSame || transport.caseInsensitiveCompare("FIFO") == .orderedSame {
            return "内置"
        }
        let lower = transport.lowercased()
        if lower.contains("bluetooth") {
            return "蓝牙"
        }
        if lower.contains("usb") {
            return "USB"
        }
        return transport.isEmpty ? "外接" : transport
    }

    var hardwareCodeBadge: String {
        String(format: "%04X:%04X", vendorID, productID)
    }

    var sfSymbolName: String {
        if isBuiltIn {
            return "laptopcomputer"
        }
        if transport.lowercased().contains("bluetooth") {
            return "keyboard.badge.ellipsis"
        }
        return "keyboard"
    }
}

struct ScannedKeyboardKey: Equatable {
    let deviceID: String?
    let deviceName: String?
    let keyCode: UInt16
    let hidUsage: UInt32
    let modifierRawValue: UInt
    let displayName: String
}

final class KeyboardDeviceManager: ObservableObject {
    static let shared = KeyboardDeviceManager()

    private static let logger = Logger(subsystem: "cn.netkiller.inputmethod.volley", category: "KeyboardHID")

    @Published private(set) var connectedKeyboards: [KeyboardDeviceInfo] = []
    @Published private(set) var hasInputMonitoringPermission: Bool = false
    @Published private(set) var lastActiveDeviceID: String? = nil
    @Published private(set) var liveScanningModifiers: NSEvent.ModifierFlags = []

    struct ResolvedKeyboardSource: Equatable {
        let deviceID: String
        let vendorID: Int
        let productID: Int
        let hidUsage: UInt32?
    }

    private struct RecentHIDKeyDown {
        let deviceID: String
        let vendorID: Int
        let productID: Int
        let hidUsage: UInt32
        let macKeyCode: UInt16?
        let uptimeNs: UInt64
    }

    private struct PendingStandaloneModifier {
        let deviceID: String
        let deviceName: String
        let hidUsage: UInt32
        let macKeyCode: UInt16
    }

    private let stateLock = NSLock()
    private var recentKeyDowns: [RecentHIDKeyDown] = []
    private var heldKeySources: [UInt16: ResolvedKeyboardSource] = [:]
    private var heldHIDModifierUsages: Set<UInt32> = []
    private var pendingScanModifier: PendingStandaloneModifier? = nil
    private var lastEventSource: ResolvedKeyboardSource? = nil
    private var lastEventUptimeNs: UInt64 = 0
    private var devicePointerToInfo: [UnsafeRawPointer: KeyboardDeviceInfo] = [:]
    private var hidConnectedMap: [String: KeyboardDeviceInfo] = [:]

    /// Optional macro-scan callback invoked on the main thread when a physical key is pressed via HID.
    private var scanHandlerLock = NSLock()
    private var activeScanHandler: ((ScannedKeyboardKey) -> Void)? = nil

    private var hidThread: Thread? = nil
    private var hidRunLoop: CFRunLoop? = nil
    private var hidManager: IOHIDManager? = nil
    private var isStarted: Bool = false
    private var permissionRetryTimer: Timer? = nil

    private init() {
        hasInputMonitoringPermission = Self.checkInputMonitoringPermission()
    }

    // MARK: - Permission Management

    static func checkInputMonitoringPermission() -> Bool {
        CGPreflightListenEventAccess()
            || IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    @discardableResult
    func requestInputMonitoringPermission() -> Bool {
        // 1. Standard TCC request APIs for kTCCServiceListenEvent (Input Monitoring)
        let cgGranted = CGRequestListenEventAccess()
        let hidGranted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)

        // 2. Also probe a passive .listenOnly CGEventTap so WindowServer registers volley.app
        //    into System Settings -> Privacy & Security -> Input Monitoring even when
        //    CGRequestListenEventAccess() alone returns immediately without prompting.
        if !cgGranted && !hidGranted {
            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            if let probeTap = CGEvent.tapCreate(
                tap: .cghidEventTap,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: mask,
                callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
                userInfo: nil
            ) {
                CFMachPortInvalidate(probeTap)
            }
        }

        let granted = cgGranted || hidGranted || Self.checkInputMonitoringPermission()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let nowGranted = granted || Self.checkInputMonitoringPermission()
            self.hasInputMonitoringPermission = nowGranted
            if nowGranted {
                self.stopPermissionRetryTimer()
                self.restartHIDMonitor()
            } else {
                // Re-attempt IOHIDManagerOpen so IOKit also notifies tccd, then open System Settings
                // after a brief delay so tccd finishes writing the entry before Settings reads it.
                self.restartHIDMonitor()
                self.schedulePermissionRetryTimerIfNeeded()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.openInputMonitoringSettings()
                }
            }
            self.refreshConnectedKeyboards()
        }
        return granted
    }

    func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    /// Gracefully exits the IME process so macOS InputMethodKit relaunches it cleanly
    /// (required by macOS for newly granted Input Monitoring TCC permissions to take effect).
    func relaunchInputMethod() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSApp.terminate(nil)
        }
    }

    private func schedulePermissionRetryTimerIfNeeded() {
        guard !hasInputMonitoringPermission else {
            stopPermissionRetryTimer()
            return
        }
        guard permissionRetryTimer == nil else { return }
        permissionRetryTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let permitted = Self.checkInputMonitoringPermission()
            if permitted {
                self.hasInputMonitoringPermission = true
                self.stopPermissionRetryTimer()
                self.restartHIDMonitor()
                self.refreshConnectedKeyboards()
            }
        }
    }

    private func stopPermissionRetryTimer() {
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = nil
    }

    // MARK: - Lifecycle

    func start() {
        stateLock.lock()
        let alreadyStarted = isStarted
        isStarted = true
        stateLock.unlock()

        let permitted = Self.checkInputMonitoringPermission()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.hasInputMonitoringPermission != permitted {
                self.hasInputMonitoringPermission = permitted
            }
            if !permitted {
                self.schedulePermissionRetryTimerIfNeeded()
            } else {
                self.stopPermissionRetryTimer()
            }
        }

        if !alreadyStarted {
            startHIDThread()
        }
        refreshConnectedKeyboards()
    }

    func stop() {
        stateLock.lock()
        isStarted = false
        let rl = hidRunLoop
        hidRunLoop = nil
        stateLock.unlock()

        if let rl {
            CFRunLoopStop(rl)
        }
        hidThread = nil
    }

    func restartHIDMonitor() {
        stop()
        start()
    }

    func refreshPermissionAndDevices() {
        let wasPermitted = hasInputMonitoringPermission
        let nowPermitted = Self.checkInputMonitoringPermission()
        DispatchQueue.main.async { [weak self] in
            if self?.hasInputMonitoringPermission != nowPermitted {
                self?.hasInputMonitoringPermission = nowPermitted
            }
        }
        if nowPermitted && !wasPermitted {
            restartHIDMonitor()
        } else {
            refreshConnectedKeyboards()
        }
    }

    // MARK: - Macro Scanning Hook

    func setMacroScanHandler(_ handler: ((ScannedKeyboardKey) -> Void)?) {
        scanHandlerLock.lock()
        activeScanHandler = handler
        scanHandlerLock.unlock()

        stateLock.lock()
        pendingScanModifier = nil
        stateLock.unlock()

        if handler == nil {
            DispatchQueue.main.async { [weak self] in
                self?.liveScanningModifiers = []
            }
        }
    }

    private func currentHIDModifiersLocked() -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        for usage in heldHIDModifierUsages {
            if let bit = HIDKeyMapping.modifierFlag(forHIDUsage: usage) {
                flags.insert(bit)
            }
        }
        return flags
    }

    // MARK: - Real-time Keyboard Source Resolution

    /// Resolves which physical keyboard produced the given macOS keyDown `keyCode`.
    /// When `allowBriefWaitForHID` is true and the keyCode is a known mapped key not yet observed in the
    /// recent HID ring buffer, waits briefly (up to 3ms) so the dedicated HID thread can record the packet
    /// ahead of CGEventTap/IMK delivery.
    func resolveKeyboardSource(
        forKeyCode keyCode: UInt16,
        isRepeat: Bool = false,
        allowBriefWaitForHID: Bool = true
    ) -> ResolvedKeyboardSource? {
        if let exact = lookupExactKeyboardSource(forKeyCode: keyCode, isRepeat: isRepeat) {
            return exact
        }

        // Wait up to 3ms if HID is authorized and this is a known keyCode whose HID report may still be in flight
        if allowBriefWaitForHID,
           hasInputMonitoringPermission,
           !isRepeat,
           HIDKeyMapping.macKeyCodeToHIDUsage[keyCode] != nil {
            for _ in 0..<3 {
                usleep(1000) // 1ms
                if let exact = lookupExactKeyboardSource(forKeyCode: keyCode, isRepeat: false) {
                    return exact
                }
            }
        }

        let now = DispatchTime.now().uptimeNanoseconds
        stateLock.lock()
        defer { stateLock.unlock() }

        // Fallback to most recently active HID keyboard within 500ms (covers rare unmapped keys)
        if let last = lastEventSource, now >= lastEventUptimeNs, (now - lastEventUptimeNs) <= 500_000_000 {
            return last
        }

        return nil
    }

    private func lookupExactKeyboardSource(forKeyCode keyCode: UInt16, isRepeat: Bool) -> ResolvedKeyboardSource? {
        let now = DispatchTime.now().uptimeNanoseconds

        stateLock.lock()
        defer { stateLock.unlock() }

        // 1. Exact match in recent key-down ring buffer (prefer newest within 250ms, or 10s for key repeat)
        let matchWindowNs: UInt64 = isRepeat ? 10_000_000_000 : 250_000_000
        for item in recentKeyDowns.reversed() {
            if now >= item.uptimeNs && (now - item.uptimeNs) <= matchWindowNs {
                if item.macKeyCode == keyCode {
                    return ResolvedKeyboardSource(
                        deviceID: item.deviceID,
                        vendorID: item.vendorID,
                        productID: item.productID,
                        hidUsage: item.hidUsage
                    )
                }
            }
        }

        // 2. Currently held key (handles OS-synthesized key repeat accurately)
        if let held = heldKeySources[keyCode] {
            return held
        }

        return nil
    }

    // MARK: - Device Enumeration (IOHIDManager + IORegistry Fallback)

    func refreshConnectedKeyboards() {
        let registryDevices = Self.enumerateKeyboardsFromIORegistry()

        stateLock.lock()
        let hidDevices = Array(hidConnectedMap.values)
        stateLock.unlock()

        let merged = Self.deduplicateAndNormalize(hidDevices + registryDevices)
        let permitted = Self.checkInputMonitoringPermission()
        DispatchQueue.main.async { [weak self] in
            if self?.connectedKeyboards != merged {
                self?.connectedKeyboards = merged
            }
            if self?.hasInputMonitoringPermission != permitted {
                self?.hasInputMonitoringPermission = permitted
            }
        }
    }

    // MARK: - Dedicated HID CFRunLoop Thread

    private func startHIDThread() {
        let thread = Thread { [weak self] in
            self?.runHIDLoop()
        }
        thread.name = "cn.netkiller.volley.hid-monitor"
        thread.qualityOfService = .userInteractive
        hidThread = thread
        thread.start()
    }

    private func runHIDLoop() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [[String: Any]] = [
            [
                kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keyboard,
            ],
            [
                kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Keypad,
            ],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let me = Unmanaged<KeyboardDeviceManager>.fromOpaque(ctx).takeUnretainedValue()
            me.handleHIDDeviceMatched(device)
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let me = Unmanaged<KeyboardDeviceManager>.fromOpaque(ctx).takeUnretainedValue()
            me.handleHIDDeviceRemoved(device)
        }, context)

        IOHIDManagerRegisterInputValueCallback(manager, { ctx, _, sender, value in
            guard let ctx else { return }
            let me = Unmanaged<KeyboardDeviceManager>.fromOpaque(ctx).takeUnretainedValue()
            me.handleHIDInputValue(sender: sender, value: value)
        }, context)

        guard let currentRL = CFRunLoopGetCurrent() else { return }
        stateLock.lock()
        hidRunLoop = currentRL
        hidManager = manager
        stateLock.unlock()

        IOHIDManagerScheduleWithRunLoop(manager, currentRL, CFRunLoopMode.defaultMode.rawValue)
        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            Self.logger.info("IOHIDManagerOpen returned \(openResult) (Input Monitoring may not be granted yet)")
        } else {
            if let cfSet = IOHIDManagerCopyDevices(manager),
               let devices = cfSet as? Set<IOHIDDevice> {
                for dev in devices {
                    handleHIDDeviceMatched(dev)
                }
            }
        }

        CFRunLoopRun()

        IOHIDManagerUnscheduleFromRunLoop(manager, currentRL, CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))

        stateLock.lock()
        if hidManager === manager {
            hidManager = nil
            devicePointerToInfo.removeAll()
            hidConnectedMap.removeAll()
            heldKeySources.removeAll()
            heldHIDModifierUsages.removeAll()
            pendingScanModifier = nil
        }
        stateLock.unlock()
    }

    private func handleHIDDeviceMatched(_ device: IOHIDDevice) {
        guard let info = Self.deviceInfo(from: device) else { return }
        let ptr = Unmanaged.passUnretained(device).toOpaque()

        stateLock.lock()
        devicePointerToInfo[UnsafeRawPointer(ptr)] = info
        hidConnectedMap[info.id] = info
        stateLock.unlock()

        refreshConnectedKeyboards()
        CapsLockHIDRemapper.shared.reapplyIfActive()
    }

    private func handleHIDDeviceRemoved(_ device: IOHIDDevice) {
        let ptr = Unmanaged.passUnretained(device).toOpaque()

        stateLock.lock()
        if let removed = devicePointerToInfo.removeValue(forKey: UnsafeRawPointer(ptr)) {
            let stillReferenced = devicePointerToInfo.values.contains(where: { $0.id == removed.id })
            if !stillReferenced {
                hidConnectedMap.removeValue(forKey: removed.id)
            }
            heldKeySources = heldKeySources.filter { $0.value.deviceID != removed.id }
        }
        stateLock.unlock()

        refreshConnectedKeyboards()
    }

    private func handleHIDInputValue(sender: UnsafeMutableRawPointer?, value: IOHIDValue) {
        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        let rawUsage = IOHIDElementGetUsage(element)

        // Standard Keyboard/Keypad page (0x07), plus Apple/macOS Fn (Globe) key:
        //   - AppleVendorTopCase (0x00FF), Usage 0x0003 (KeyboardFn)
        //   - Consumer (0x000C), Usage 0x029D (AC Next Keyboard Layout / Globe)
        let isAppleFnKey = (usagePage == 0x00FF && rawUsage == 0x0003)
            || (usagePage == UInt32(kHIDPage_Consumer) && rawUsage == 0x029D)

        let usage: UInt32
        let macKeyCode: UInt16?
        let isModifier: Bool
        if isAppleFnKey {
            usage = 0xFF0003
            macKeyCode = 63 // kVK_Function
            isModifier = true
        } else {
            guard usagePage == UInt32(kHIDPage_KeyboardOrKeypad) else { return }
            // Valid USB HID Keyboard/Keypad usages range from 0x04 ('A') through 0xE7 (Right GUI)
            guard rawUsage >= 0x04 && rawUsage <= 0xE7 else { return }
            usage = rawUsage
            macKeyCode = HIDKeyMapping.macKeyCode(forHIDUsage: usage)
            isModifier = HIDKeyMapping.isModifierHIDUsage(usage)
        }

        let pressed = IOHIDValueGetIntegerValue(value) != 0
        let device = IOHIDElementGetDevice(element)
        let devPtr = UnsafeRawPointer(Unmanaged.passUnretained(device).toOpaque())

        let info: KeyboardDeviceInfo?
        stateLock.lock()
        if let cached = devicePointerToInfo[devPtr] {
            info = cached
        } else if let sender, let cached = devicePointerToInfo[UnsafeRawPointer(sender)] {
            info = cached
        } else if let parsed = Self.deviceInfo(from: device) {
            devicePointerToInfo[devPtr] = parsed
            hidConnectedMap[parsed.id] = parsed
            info = parsed
        } else {
            info = nil
        }

        guard let deviceInfo = info else {
            stateLock.unlock()
            return
        }

        let source = ResolvedKeyboardSource(
            deviceID: deviceInfo.id,
            vendorID: deviceInfo.vendorID,
            productID: deviceInfo.productID,
            hidUsage: usage
        )
        let now = DispatchTime.now().uptimeNanoseconds

        var completedStandaloneModifier: PendingStandaloneModifier? = nil
        let hidModifiersSnapshot: NSEvent.ModifierFlags

        if pressed {
            lastEventSource = source
            lastEventUptimeNs = now

            if isModifier {
                heldHIDModifierUsages.insert(usage)
                if let macKeyCode {
                    // Only track standalone modifier if no other modifier was already held
                    if heldHIDModifierUsages.count == 1 {
                        pendingScanModifier = PendingStandaloneModifier(
                            deviceID: deviceInfo.id,
                            deviceName: deviceInfo.displayName,
                            hidUsage: usage,
                            macKeyCode: macKeyCode
                        )
                    } else {
                        pendingScanModifier = nil
                    }
                }
            } else {
                // Pressing any non-modifier key cancels standalone modifier scanning
                pendingScanModifier = nil
            }

            if let macKeyCode {
                heldKeySources[macKeyCode] = source
            }

            recentKeyDowns.append(RecentHIDKeyDown(
                deviceID: deviceInfo.id,
                vendorID: deviceInfo.vendorID,
                productID: deviceInfo.productID,
                hidUsage: usage,
                macKeyCode: macKeyCode,
                uptimeNs: now
            ))
            if recentKeyDowns.count > 24 {
                recentKeyDowns.removeFirst(recentKeyDowns.count - 24)
            }
        } else {
            if isModifier {
                heldHIDModifierUsages.remove(usage)
                if let pending = pendingScanModifier,
                   pending.hidUsage == usage,
                   pending.deviceID == deviceInfo.id {
                    completedStandaloneModifier = pending
                    pendingScanModifier = nil
                }
            }
            if let macKeyCode, heldKeySources[macKeyCode]?.deviceID == deviceInfo.id {
                heldKeySources.removeValue(forKey: macKeyCode)
            }
        }
        hidModifiersSnapshot = currentHIDModifiersLocked()
        stateLock.unlock()

        scanHandlerLock.lock()
        let scanHandler = activeScanHandler
        scanHandlerLock.unlock()

        if let scanHandler {
            if isModifier {
                DispatchQueue.main.async { [weak self] in
                    self?.liveScanningModifiers = hidModifiersSnapshot
                }
                // If user tapped a standalone modifier key (e.g. Right Command or Option) and released it, capture it!
                if !pressed, let standalone = completedStandaloneModifier {
                    DispatchQueue.main.async {
                        let scanned = ScannedKeyboardKey(
                            deviceID: standalone.deviceID,
                            deviceName: standalone.deviceName,
                            keyCode: standalone.macKeyCode,
                            hidUsage: standalone.hidUsage,
                            modifierRawValue: 0,
                            displayName: HIDKeyMapping.formatShortcut(keyCode: standalone.macKeyCode, modifiers: [])
                        )
                        scanHandler(scanned)
                    }
                }
            } else if pressed, let macKeyCode {
                DispatchQueue.main.async {
                    let mods = hidModifiersSnapshot.union(NSEvent.modifierFlags).intersection(HIDKeyMapping.macroModifierMask)
                    let scanned = ScannedKeyboardKey(
                        deviceID: deviceInfo.id,
                        deviceName: deviceInfo.displayName,
                        keyCode: macKeyCode,
                        hidUsage: usage,
                        modifierRawValue: mods.rawValue,
                        displayName: HIDKeyMapping.formatShortcut(keyCode: macKeyCode, modifiers: mods, hidUsage: usage)
                    )
                    scanHandler(scanned)
                }
            }
            return
        }

        if pressed {
            let activeID = deviceInfo.id
            DispatchQueue.main.async { [weak self] in
                if self?.lastActiveDeviceID != activeID {
                    self?.lastActiveDeviceID = activeID
                }
            }

            // Fallback trigger when Accessibility CGEventTap is not active yet:
            // covers `.runScript` everywhere and special keys / modifier combos (like Cmd+O or F13-F20)
            // that macOS apps frequently swallow before IMKInputController.
            if !isModifier, let macKeyCode {
                let devID = deviceInfo.id
                let vid = deviceInfo.vendorID
                let pid = deviceInfo.productID
                DispatchQueue.main.async {
                    guard !MacroExecutionManager.shared.isEventTapActive,
                          !SettingsWindowController.shared.isWindowKey else {
                        return
                    }
                    let settings = VolleySettings.shared
                    let connectedIDs = Set(KeyboardDeviceManager.shared.connectedKeyboards.map(\.id))
                    guard settings.keyboardRole(forDeviceID: devID, vendorID: vid, productID: pid, connectedIDs: connectedIDs) == .macro else {
                        return
                    }
                    let mods = hidModifiersSnapshot.union(NSEvent.modifierFlags).intersection(HIDKeyMapping.macroModifierMask)
                    if let macro = settings.matchingMacro(
                        forDeviceID: devID,
                        vendorID: vid,
                        productID: pid,
                        connectedIDs: connectedIDs,
                        keyCode: macKeyCode,
                        hidUsage: usage,
                        modifiers: mods
                    ) {
                        let isSpecialOrCombo = !mods.intersection([.command, .control, .option]).isEmpty
                            || (usage >= 0x46 && usage <= 0x48) // PrtSc, ScrLk, Pause
                            || (usage >= 0x68 && usage <= 0x6F) // F13..F20
                        if macro.actionType == .runScript || isSpecialOrCombo {
                            MacroExecutionManager.shared.execute(macro: macro)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Device Property Extraction & Normalization

    private static func deviceInfo(from device: IOHIDDevice) -> KeyboardDeviceInfo? {
        let primaryUsagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue ?? 0
        let primaryUsage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.intValue ?? 0
        let usagePairs = (IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]]) ?? []
        let product = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let manufacturer = (IOHIDDeviceGetProperty(device, kIOHIDManufacturerKey as CFString) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let vendorID = (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let productID = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let locationID = (IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let serial = (IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isBuiltIn = (IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? NSNumber)?.boolValue ?? false

        return buildFilteredDeviceInfo(
            primaryUsagePage: primaryUsagePage,
            primaryUsage: primaryUsage,
            usagePairs: usagePairs,
            product: product,
            manufacturer: manufacturer,
            vendorID: vendorID,
            productID: productID,
            locationID: locationID,
            serial: serial,
            transport: transport,
            isBuiltIn: isBuiltIn
        )
    }

    private static func enumerateKeyboardsFromIORegistry() -> [KeyboardDeviceInfo] {
        var found: [KeyboardDeviceInfo] = []
        let serviceClasses = ["IOHIDDevice", "IOHIDEventService"]

        for className in serviceClasses {
            var iterator: io_iterator_t = 0
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator)
            guard kr == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }

            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer {
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }

                var propsRef: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(service, &propsRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                      let dict = propsRef?.takeRetainedValue() as? [String: Any] else {
                    continue
                }

                let primaryUsagePage = (dict[kIOHIDPrimaryUsagePageKey as String] as? NSNumber)?.intValue ?? 0
                let primaryUsage = (dict[kIOHIDPrimaryUsageKey as String] as? NSNumber)?.intValue ?? 0
                let usagePairs = (dict[kIOHIDDeviceUsagePairsKey as String] as? [[String: Any]]) ?? []
                let product = (dict[kIOHIDProductKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let manufacturer = (dict[kIOHIDManufacturerKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let vendorID = (dict[kIOHIDVendorIDKey as String] as? NSNumber)?.intValue ?? 0
                let productID = (dict[kIOHIDProductIDKey as String] as? NSNumber)?.intValue ?? 0
                let locationID = (dict[kIOHIDLocationIDKey as String] as? NSNumber)?.intValue ?? 0
                let serial = (dict[kIOHIDSerialNumberKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let transport = (dict[kIOHIDTransportKey as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let isBuiltIn = (dict[kIOHIDBuiltInKey as String] as? NSNumber)?.boolValue ?? false

                if let info = buildFilteredDeviceInfo(
                    primaryUsagePage: primaryUsagePage,
                    primaryUsage: primaryUsage,
                    usagePairs: usagePairs,
                    product: product,
                    manufacturer: manufacturer,
                    vendorID: vendorID,
                    productID: productID,
                    locationID: locationID,
                    serial: serial,
                    transport: transport,
                    isBuiltIn: isBuiltIn
                ) {
                    found.append(info)
                }
            }
        }

        return found
    }

    static func buildFilteredDeviceInfo(
        primaryUsagePage: Int,
        primaryUsage: Int,
        usagePairs: [[String: Any]] = [],
        product: String,
        manufacturer: String,
        vendorID: Int,
        productID: Int,
        locationID: Int,
        serial: String,
        transport: String,
        isBuiltIn: Bool
    ) -> KeyboardDeviceInfo? {
        // Accept devices whose primary usage OR DeviceUsagePairs include Generic Desktop Keyboard (6) or Keypad (7).
        // Many NKRO / gaming keyboards (e.g. Sino Wealth 258A:002A) report primary=(1,128) on their active NKRO
        // interface while declaring (1,6) in DeviceUsagePairs!
        let primaryIsKeyboard = (primaryUsagePage == kHIDPage_GenericDesktop)
            && (primaryUsage == kHIDUsage_GD_Keyboard || primaryUsage == kHIDUsage_GD_Keypad)
        let pairsContainKeyboard = usagePairs.contains { pair in
            let up = (pair[kIOHIDDeviceUsagePageKey as String] as? NSNumber)?.intValue ?? 0
            let u = (pair[kIOHIDDeviceUsageKey as String] as? NSNumber)?.intValue ?? 0
            return up == kHIDPage_GenericDesktop && (u == kHIDUsage_GD_Keyboard || u == kHIDUsage_GD_Keypad)
        }
        guard primaryIsKeyboard || pairsContainKeyboard else {
            return nil
        }

        // Ignore synthetic/anonymous phantom entries
        if product.isEmpty && vendorID == 0 && productID == 0 {
            return nil
        }

        // Exclude non-keyboard HID accessories (mice, standalone trackpads, headsets, Touch Bar)
        let lowerName = product.lowercased()
        let looksLikeKeyboard = lowerName.contains("keyboard")
            || lowerName.contains("keypad")
            || lowerName.contains("kb")
            || lowerName.contains("键盘")
        if !looksLikeKeyboard {
            let excludedKeywords = ["mouse", "trackpad", "headset", "touch bar", "airpods", "earpods", "btm"]
            if excludedKeywords.contains(where: { lowerName.contains($0) }) {
                return nil
            }
            if primaryUsagePage == kHIDPage_GenericDesktop
                && (primaryUsage == kHIDUsage_GD_Mouse || primaryUsage == kHIDUsage_GD_Pointer) {
                return nil
            }
        }

        let normalizedSerial = normalizedSerialNumber(serial)
        let stableID = makeStableDeviceID(
            vendorID: vendorID,
            productID: productID,
            locationID: locationID,
            serialNumber: normalizedSerial,
            transport: transport,
            product: product
        )

        let displayProduct = product.isEmpty
            ? (manufacturer.isEmpty ? "外接键盘 (\(String(format: "%04X:%04X", vendorID, productID)))" : "\(manufacturer) 键盘")
            : product

        let builtInResolved = isBuiltIn
            || lowerName.contains("internal keyboard")
            || transport.caseInsensitiveCompare("SPI") == .orderedSame
            || transport.caseInsensitiveCompare("FIFO") == .orderedSame

        return KeyboardDeviceInfo(
            id: stableID,
            productName: displayProduct,
            manufacturer: manufacturer,
            vendorID: vendorID,
            productID: productID,
            locationID: locationID,
            serialNumber: normalizedSerial,
            transport: transport,
            isBuiltIn: builtInResolved
        )
    }

    private static func normalizedSerialNumber(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        // Ignore dummy serial numbers like "00000000"
        if trimmed.allSatisfy({ $0 == "0" || $0 == "-" || $0 == ":" }) {
            return ""
        }
        return trimmed
    }

    static func makeStableDeviceID(
        vendorID: Int,
        productID: Int,
        locationID: Int,
        serialNumber: String,
        transport: String,
        product: String
    ) -> String {
        let vidHex = String(format: "%04X", vendorID)
        let pidHex = String(format: "%04X", productID)
        if !serialNumber.isEmpty {
            return "\(vidHex):\(pidHex):sn:\(serialNumber)"
        }
        if locationID != 0 {
            let locHex = String(format: "%08X", UInt32(bitPattern: Int32(truncatingIfNeeded: locationID)))
            return "\(vidHex):\(pidHex):loc:\(locHex)"
        }
        let tag = transport.isEmpty ? product : transport
        return "\(vidHex):\(pidHex):\(tag)"
    }

    /// Deduplicates multi-interface HID entries belonging to the same physical keyboard,
    /// sorts built-in first then alphabetically, and numbers duplicate product names.
    static func deduplicateAndNormalize(_ raw: [KeyboardDeviceInfo]) -> [KeyboardDeviceInfo] {
        var byID: [String: KeyboardDeviceInfo] = [:]
        for item in raw {
            if let existing = byID[item.id] {
                // Prefer the richer entry (more complete name/manufacturer/transport)
                let existingScore = (existing.manufacturer.isEmpty ? 0 : 1) + (existing.transport.isEmpty ? 0 : 1) + existing.productName.count
                let newScore = (item.manufacturer.isEmpty ? 0 : 1) + (item.transport.isEmpty ? 0 : 1) + item.productName.count
                if newScore > existingScore {
                    byID[item.id] = item
                }
            } else {
                byID[item.id] = item
            }
        }

        var list = Array(byID.values).sorted { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn {
                return lhs.isBuiltIn && !rhs.isBuiltIn
            }
            if lhs.productName != rhs.productName {
                return lhs.productName.localizedCaseInsensitiveCompare(rhs.productName) == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        // Number identical product names so users can tell two identical keyboards apart
        var nameCounts: [String: Int] = [:]
        for item in list {
            nameCounts[item.productName, default: 0] += 1
        }
        var seenCount: [String: Int] = [:]
        for idx in list.indices {
            let name = list[idx].productName
            if (nameCounts[name] ?? 0) > 1 {
                let n = (seenCount[name] ?? 0) + 1
                seenCount[name] = n
                list[idx].duplicateIndex = n
            } else {
                list[idx].duplicateIndex = nil
            }
        }

        return list
    }
}
