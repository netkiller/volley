//
//  SettingsWindowController.swift
//  volley
//
//  Native macOS SwiftUI Preferences window for Volley 速录,
//  including live simultaneous-key (并击/NKRO) detection on the Shuangpin keyboard chart.
//

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

private struct RunningAppOption: Identifiable, Hashable {
    var id: String { bundleID }
    let bundleID: String
    let displayName: String
}

private enum ChordTestResult: Equatable {
    case idle
    case supported
    case notSupported
}

private final class SettingsUIState: ObservableObject {
    @Published var selectedTab: Int = 0
    @Published var learnedCount: Int = 0
    @Published var englishLearnedCount: Int = 0
    @Published var englishCustomWordCount: Int = 0
    @Published var showResetConfirm: Bool = false
    @Published var copiedToast: String? = nil
    @Published var systemCapsLockSwitchEnabled: Bool = false
    @Published var systemPerDocumentInputEnabled: Bool = false

    // Live keyboard chord / NKRO test state (used in 双拼布局 & 拼音布局 tabs)
    @Published var pressedKeyCodes: Set<UInt16> = []
    @Published var pressedKeys: Set<String> = []
    @Published var chordTestResult: ChordTestResult = .idle

    // Local AI continuation test playground state (no @State macro used)
    @Published var aiTestPrompt: String = "今天下午的会议主要讨论"
    @Published var aiTestOutput: String = ""
    @Published var aiTestLatencyMs: Int? = nil
    @Published var aiTestError: String? = nil
    @Published var aiTestRunning: Bool = false

    private var maxSimultaneousInBurst: Int = 0
    private var aiTestTask: Task<Void, Never>? = nil

    func runAITest(settings: VolleySettings) {
        aiTestTask?.cancel()
        aiTestError = nil
        aiTestOutput = ""
        aiTestLatencyMs = nil

        guard let modelURL = settings.activeLLMModelURL else {
            aiTestError = "请先下载一个预设模型，或导入本地 .gguf 模型文件。"
            return
        }
        guard let usableContext = CompletionEngine.extractUsableContext(from: aiTestPrompt) else {
            aiTestError = "请输入至少 4 个汉字且未以句号/问号结尾的测试上下文。"
            return
        }

        aiTestRunning = true
        let maxChars = settings.llmMaxChars
        let isBaseModel = settings.activeLLMIsBaseModel
        let prompt = CompletionEngine.buildPrompt(context: usableContext, isBaseModel: isBaseModel)
        let maxTokens = CompletionEngine.recommendedMaxTokens(forMaxChars: maxChars)

        aiTestTask = Task { @MainActor [weak self] in
            defer { self?.aiTestRunning = false }
            let response = await LocalLLMServerManager.shared.complete(
                prompt: prompt,
                maxTokens: maxTokens,
                stopSequences: CompletionEngine.defaultStopSequences,
                modelURL: modelURL,
                timeoutSeconds: 10.0
            )
            guard let self, !Task.isCancelled else { return }
            guard let response else {
                if case .error(let msg) = LocalLLMServerManager.shared.state {
                    self.aiTestError = msg
                } else {
                    self.aiTestError = "推理无返回结果，请检查模型文件是否完整。"
                }
                return
            }

            self.aiTestLatencyMs = response.latencyMs
            if let sanitized = CompletionEngine.sanitize(
                rawOutput: response.text,
                context: usableContext,
                maxChars: maxChars,
                tokenProbabilities: response.tokenProbabilities
            ) {
                self.aiTestOutput = sanitized
            } else {
                let rawSnippet = response.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(20)
                if rawSnippet.isEmpty {
                    self.aiTestError = "模型返回内容为空。"
                } else {
                    self.aiTestError = "模型对当前上文置信度较低，已自动过滤（原始候选：\(rawSnippet)）"
                }
            }
        }
    }

    func chooseCustomGGUFModel(settings: VolleySettings, downloader: LLMModelDownloader) {
        let panel = NSOpenPanel()
        panel.title = "选择本地 GGUF 模型文件"
        panel.message = "请选择量化后的 .gguf 模型文件（推荐 Q4_K_M，0.3B–1.5B）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let ggufType = UTType(filenameExtension: "gguf") {
            panel.allowedContentTypes = [ggufType]
        }

        if panel.runModal() == .OK, let url = panel.url {
            settings.customLLMModelPath = url.path
            settings.selectedLLMModelID = LLMModelCatalog.customModelID
            LocalLLMServerManager.shared.stop()
            downloader.notifyStorageChanged()
        }
    }

    func refreshLearnedCount() {
        learnedCount = VolleyEngineProvider.shared.userDatabase?.totalEntryCount() ?? 0
        if let stats = VolleyEngineProvider.shared.englishPredictor?.userMemoryStats() {
            englishLearnedCount = stats.totalTracked
            englishCustomWordCount = stats.learnedCustomWords
        } else {
            englishLearnedCount = 0
            englishCustomWordCount = 0
        }
        systemCapsLockSwitchEnabled = SystemCapsLockSwitchManager.isSystemCapsLockSwitchEnabled
        systemPerDocumentInputEnabled = SystemPerDocumentInputManager.isPerDocumentInputEnabled
    }

    func copyToPasteboard(_ value: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedToast = "已复制\(label)"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            if self?.copiedToast == "已复制\(label)" {
                self?.copiedToast = nil
            }
        }
    }

    func handleTestKeyDown(keyCode: UInt16, qwertyLabel: String) {
        pressedKeyCodes.insert(keyCode)
        pressedKeys.insert(qwertyLabel)
        guard VolleySettings.shared.inputMode == .shuangpin else {
            chordTestResult = .idle
            return
        }
        if pressedKeyCodes.count > maxSimultaneousInBurst {
            maxSimultaneousInBurst = pressedKeyCodes.count
        }
        if pressedKeyCodes.count >= 2 {
            chordTestResult = .supported
        }
    }

    func handleTestKeyUp(keyCode: UInt16, qwertyLabel: String) {
        pressedKeyCodes.remove(keyCode)
        pressedKeys.remove(qwertyLabel)
        guard VolleySettings.shared.inputMode == .shuangpin else {
            if pressedKeyCodes.isEmpty {
                maxSimultaneousInBurst = 0
            }
            chordTestResult = .idle
            return
        }
        if pressedKeyCodes.isEmpty {
            if maxSimultaneousInBurst == 1 {
                chordTestResult = .notSupported
            }
            maxSimultaneousInBurst = 0
        }
    }

    // Domain lexicon management UI state (no @State macro used)
    @Published var lexiconSubTab: Int = 0 // 0 = 中文词库, 1 = 英文词库
    @Published var lexiconSearchQuery: String = ""
    @Published var lexiconImportError: String? = nil
    @Published var englishLexiconSearchQuery: String = ""
    @Published var englishLexiconImportError: String? = nil

    func importCustomEnglishLexiconFile(manager: EnglishLexiconManager) {
        englishLexiconImportError = nil
        manager.lastStatusMessage = nil

        let panel = NSOpenPanel()
        panel.title = "加载本地英文词库文件"
        panel.message = "支持纯文本词表（.txt / .tsv / .csv），每行一个单词、SQL 语句或命令（支持 # 注释）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.plainText, .commaSeparatedText, .tabSeparatedText]
        if let tsvType = UTType(filenameExtension: "tsv") { types.append(tsvType) }
        panel.allowedContentTypes = types

        if panel.runModal() == .OK {
            var importedCount = 0
            var totalEntries = 0
            for url in panel.urls {
                do {
                    let info = try manager.importCustomLexiconFile(from: url)
                    importedCount += 1
                    totalEntries += info.entryCount
                } catch {
                    englishLexiconImportError = "\(url.lastPathComponent)：\(error.localizedDescription)"
                }
            }
            if importedCount > 1 {
                manager.lastStatusMessage = "已批量加载 \(importedCount) 个英文词库，共 \(totalEntries) 条词条"
            }
        }
    }

    func importCustomLexiconFile(manager: DomainLexiconManager) {
        lexiconImportError = nil
        manager.lastStatusMessage = nil

        let panel = NSOpenPanel()
        panel.title = "加载本地词库文件"
        panel.message = "支持 Rime .dict.yaml、制表符/逗号分隔（词+拼音）及纯中文词表 (.txt)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.plainText, .commaSeparatedText, .tabSeparatedText]
        if let yamlType = UTType(filenameExtension: "yaml") { types.append(yamlType) }
        if let ymlType = UTType(filenameExtension: "yml") { types.append(ymlType) }
        if let tsvType = UTType(filenameExtension: "tsv") { types.append(tsvType) }
        panel.allowedContentTypes = types

        if panel.runModal() == .OK {
            var importedCount = 0
            var totalEntries = 0
            for url in panel.urls {
                do {
                    let info = try manager.importLexiconFile(
                        from: url,
                        lexiconDB: VolleyEngineProvider.shared.systemDatabase
                    )
                    importedCount += 1
                    totalEntries += info.entryCount
                } catch {
                    lexiconImportError = "\(url.lastPathComponent)：\(error.localizedDescription)"
                }
            }
            if importedCount > 1 {
                manager.lastStatusMessage = "已批量加载 \(importedCount) 个词库，共 \(totalEntries) 条词条"
            }
        }
    }

    enum KeyScanTarget: Equatable {
        case macroTrigger(deviceID: String)
        case macroCustomFunctionKey(deviceID: String)
        case morseStraightKey(deviceID: String)
        case morseDotKey(deviceID: String)
        case morseDashKey(deviceID: String)

        var deviceID: String {
            switch self {
            case .macroTrigger(let id),
                 .macroCustomFunctionKey(let id),
                 .morseStraightKey(let id),
                 .morseDotKey(let id),
                 .morseDashKey(let id):
                return id
            }
        }
    }

    // Keyboard assignment, macro & Morse scanning UI state (no @State macro used)
    @Published var runningApps: [RunningAppOption] = []
    @Published var activeScanTarget: KeyScanTarget? = nil
    @Published var localLiveScanModifiers: NSEvent.ModifierFlags = []
    @Published var scanMessageByKeyboardID: [String: String] = [:]
    @Published var scanMessageIsWarningByKeyboardID: [String: Bool] = [:]
    @Published var scannedKeysByKeyboardID: [String: ScannedKeyboardKey] = [:]
    @Published var scannedCustomFunctionKeysByKeyboardID: [String: ScannedKeyboardKey] = [:]
    @Published var editingMacroIDByKeyboardID: [String: UUID] = [:]
    @Published var draftTargetAppBundleIDByKeyboardID: [String: String] = [:]
    @Published var draftTargetAppNameByKeyboardID: [String: String] = [:]
    @Published var draftActionTypeByKeyboardID: [String: MacroActionType] = [:]
    @Published var draftOutputTextByKeyboardID: [String: String] = [:]
    @Published var draftFunctionKeySelectionByKeyboardID: [String: String] = [:]
    @Published var draftScriptCommandByKeyboardID: [String: String] = [:]

    func refreshRunningApps() {
        let myBundleID = Bundle.main.bundleIdentifier?.lowercased() ?? "cn.netkiller.inputmethod.volley"
        var seen = Set<String>()
        var options: [RunningAppOption] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let rawBundleID = app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawBundleID.isEmpty else {
                continue
            }
            let lower = rawBundleID.lowercased()
            guard lower != myBundleID, seen.insert(lower).inserted else { continue }
            let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = (name?.isEmpty == false) ? name! : rawBundleID
            options.append(RunningAppOption(bundleID: rawBundleID, displayName: displayName))
        }
        options.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        runningApps = options
    }

    var scanningKeyboardID: String? {
        activeScanTarget?.deviceID
    }

    private var pendingLocalStandaloneModifierKeyCode: UInt16? = nil
    var lastScanCompletedUptimeNs: UInt64 = 0

    func startKeyScan(target: KeyScanTarget, device: KeyboardDeviceInfo) {
        // Drop text field focus so the scanned keystroke is captured cleanly
        NSApp.keyWindow?.makeFirstResponder(nil)
        MorseKeyerManager.shared.reset()

        activeScanTarget = target
        localLiveScanModifiers = []
        pendingLocalStandaloneModifierKeyCode = nil
        lastScanCompletedUptimeNs = 0
        switch target {
        case .macroTrigger:
            scanMessageByKeyboardID[device.id] = "请按下「\(device.displayName)」上的按键或组合键（如 ⌘+O）…"
        case .macroCustomFunctionKey:
            scanMessageByKeyboardID[device.id] = "请在任意键盘上按下要输出的按键或组合键（如 ⌘+⇧+P）…"
        case .morseStraightKey:
            scanMessageByKeyboardID[device.id] = "请按下「\(device.displayName)」上作为电键的按键…"
        case .morseDotKey:
            scanMessageByKeyboardID[device.id] = "请按下「\(device.displayName)」上作为点键（·）的按键…"
        case .morseDashKey:
            scanMessageByKeyboardID[device.id] = "请按下「\(device.displayName)」上作为划键（−）的按键…"
        }
        scanMessageIsWarningByKeyboardID[device.id] = false

        KeyboardDeviceManager.shared.setMacroScanHandler { [weak self] scanned in
            guard let self, self.activeScanTarget == target else { return }

            // Trigger / Morse keys must come from the target physical keyboard;
            // custom output function keys may be scanned from any connected keyboard (e.g. main keyboard).
            if case .macroCustomFunctionKey = target {
                self.applyScannedKey(scanned, for: target)
                return
            }

            if let sourceID = scanned.deviceID, sourceID != device.id {
                let otherName = scanned.deviceName ?? "其他键盘"
                self.scanMessageByKeyboardID[device.id] = "检测到按键来自「\(otherName)」，请在「\(device.displayName)」上按键"
                self.scanMessageIsWarningByKeyboardID[device.id] = true
                return
            }

            self.applyScannedKey(scanned, for: target)
        }
    }

    func startMacroScan(for device: KeyboardDeviceInfo) {
        startKeyScan(target: .macroTrigger(deviceID: device.id), device: device)
    }

    private func applyScannedKey(_ scanned: ScannedKeyboardKey, for target: KeyScanTarget) {
        let deviceID = target.deviceID
        let connected = KeyboardDeviceManager.shared.connectedKeyboards
        let connectedIDs = Set(connected.map(\.id))
        let device = connected.first(where: { $0.id == deviceID })

        switch target {
        case .macroTrigger:
            scannedKeysByKeyboardID[deviceID] = scanned
        case .macroCustomFunctionKey:
            scannedCustomFunctionKeysByKeyboardID[deviceID] = scanned
            draftFunctionKeySelectionByKeyboardID[deviceID] = KeyboardMacro.customFunctionKeyID
        case .morseStraightKey:
            if let device {
                let binding = MorseKeyBinding(
                    keyCode: scanned.keyCode,
                    hidUsage: scanned.hidUsage,
                    modifierRawValue: scanned.modifierRawValue,
                    keyDisplayName: scanned.displayName
                )
                VolleySettings.shared.updateMorseConfig(for: device, connectedIDs: connectedIDs) { cfg in
                    cfg.straightKey = binding
                }
            }
        case .morseDotKey:
            if let device {
                let binding = MorseKeyBinding(
                    keyCode: scanned.keyCode,
                    hidUsage: scanned.hidUsage,
                    modifierRawValue: scanned.modifierRawValue,
                    keyDisplayName: scanned.displayName
                )
                VolleySettings.shared.updateMorseConfig(for: device, connectedIDs: connectedIDs) { cfg in
                    cfg.dotKey = binding
                }
            }
        case .morseDashKey:
            if let device {
                let binding = MorseKeyBinding(
                    keyCode: scanned.keyCode,
                    hidUsage: scanned.hidUsage,
                    modifierRawValue: scanned.modifierRawValue,
                    keyDisplayName: scanned.displayName
                )
                VolleySettings.shared.updateMorseConfig(for: device, connectedIDs: connectedIDs) { cfg in
                    cfg.dashKey = binding
                }
            }
        }

        lastScanCompletedUptimeNs = DispatchTime.now().uptimeNanoseconds
        stopMacroScan(clearMessageFor: deviceID)
    }

    func stopMacroScan(clearMessageFor deviceID: String? = nil) {
        activeScanTarget = nil
        localLiveScanModifiers = []
        pendingLocalStandaloneModifierKeyCode = nil
        KeyboardDeviceManager.shared.setMacroScanHandler(nil)
        if let target = deviceID {
            scanMessageByKeyboardID.removeValue(forKey: target)
            scanMessageIsWarningByKeyboardID.removeValue(forKey: target)
        }
    }

    func handleLocalMonitorFlagsChangedDuringScan(_ event: NSEvent) {
        guard let target = activeScanTarget else { return }
        let mods = event.modifierFlags.intersection(HIDKeyMapping.macroModifierMask)
        localLiveScanModifiers = mods

        // When Input Monitoring is granted, IOHIDManager captures exact hardware-identified keys directly.
        if KeyboardDeviceManager.shared.hasInputMonitoringPermission {
            return
        }

        guard HIDKeyMapping.isModifierKeyCode(event.keyCode),
              let flag = HIDKeyMapping.modifierFlag(forKeyCode: event.keyCode) else {
            return
        }

        let isPressed: Bool
        if flag == .capsLock {
            isPressed = event.modifierFlags.contains(.capsLock)
        } else if flag == .function {
            isPressed = event.modifierFlags.contains(.function)
        } else {
            isPressed = mods.contains(flag)
        }

        if isPressed {
            if mods.rawValue == flag.rawValue || flag == .capsLock || flag == .function {
                pendingLocalStandaloneModifierKeyCode = event.keyCode
            } else {
                pendingLocalStandaloneModifierKeyCode = nil
            }
        } else if pendingLocalStandaloneModifierKeyCode == event.keyCode {
            pendingLocalStandaloneModifierKeyCode = nil
            let scanned = ScannedKeyboardKey(
                deviceID: target.deviceID,
                deviceName: nil,
                keyCode: event.keyCode,
                hidUsage: HIDKeyMapping.hidUsage(forMacKeyCode: event.keyCode),
                modifierRawValue: 0,
                displayName: HIDKeyMapping.formatShortcut(keyCode: event.keyCode, modifiers: [])
            )
            applyScannedKey(scanned, for: target)
        }
    }

    func handleLocalMonitorKeyDownDuringScan(_ event: NSEvent) {
        guard let target = activeScanTarget else { return }
        pendingLocalStandaloneModifierKeyCode = nil
        if HIDKeyMapping.isModifierKeyCode(event.keyCode) {
            return
        }

        // When Input Monitoring is granted, IOHIDManager delivers exact hardware-identified keys directly.
        if KeyboardDeviceManager.shared.hasInputMonitoringPermission {
            return
        }

        // Fallback when Input Monitoring has not been granted yet so scanning still works locally.
        let mods = event.modifierFlags.intersection(HIDKeyMapping.macroModifierMask)
        let scanned = ScannedKeyboardKey(
            deviceID: target.deviceID,
            deviceName: nil,
            keyCode: event.keyCode,
            hidUsage: HIDKeyMapping.hidUsage(forMacKeyCode: event.keyCode),
            modifierRawValue: mods.rawValue,
            displayName: HIDKeyMapping.formatShortcut(keyCode: event.keyCode, modifiers: mods)
        )
        applyScannedKey(scanned, for: target)
    }

    func completeScanFromTapBackupIfStillScanning(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard let target = activeScanTarget else { return }
        if HIDKeyMapping.isModifierKeyCode(keyCode) {
            return
        }
        let hidUsage = HIDKeyMapping.hidUsage(forMacKeyCode: keyCode)
        let mods = modifiers.intersection(HIDKeyMapping.macroModifierMask)
        let scanned = ScannedKeyboardKey(
            deviceID: target.deviceID,
            deviceName: nil,
            keyCode: keyCode,
            hidUsage: hidUsage,
            modifierRawValue: mods.rawValue,
            displayName: HIDKeyMapping.formatShortcut(keyCode: keyCode, modifiers: mods, hidUsage: hidUsage)
        )
        applyScannedKey(scanned, for: target)
    }

    func canAddMacro(for deviceID: String) -> Bool {
        guard scannedKeysByKeyboardID[deviceID] != nil else { return false }
        let actionType = draftActionTypeByKeyboardID[deviceID] ?? .insertText
        switch actionType {
        case .insertText:
            return !(draftOutputTextByKeyboardID[deviceID] ?? "").isEmpty
        case .functionKey:
            let selection = draftFunctionKeySelectionByKeyboardID[deviceID] ?? KeyboardMacro.customFunctionKeyID
            if selection == KeyboardMacro.customFunctionKeyID {
                return scannedCustomFunctionKeysByKeyboardID[deviceID] != nil
            }
            return MacroFunctionKey(rawValue: selection) != nil
        case .runScript:
            return !(draftScriptCommandByKeyboardID[deviceID] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        }
    }

    func beginEditingMacro(_ macro: KeyboardMacro, for device: KeyboardDeviceInfo) {
        if activeScanTarget?.deviceID == device.id {
            stopMacroScan(clearMessageFor: device.id)
        }
        refreshRunningApps()
        editingMacroIDByKeyboardID[device.id] = macro.id
        scannedKeysByKeyboardID[device.id] = ScannedKeyboardKey(
            deviceID: device.id,
            deviceName: device.displayName,
            keyCode: macro.keyCode,
            hidUsage: macro.hidUsage,
            modifierRawValue: macro.modifierRawValue,
            displayName: macro.keyDisplayName
        )
        draftTargetAppBundleIDByKeyboardID[device.id] = macro.targetAppBundleID ?? ""
        draftTargetAppNameByKeyboardID[device.id] = macro.targetAppName ?? ""
        draftActionTypeByKeyboardID[device.id] = macro.actionType
        draftOutputTextByKeyboardID[device.id] = macro.outputText
        if macro.isCustomFunctionKey, let customCode = macro.customFunctionKeyCode {
            draftFunctionKeySelectionByKeyboardID[device.id] = KeyboardMacro.customFunctionKeyID
            scannedCustomFunctionKeysByKeyboardID[device.id] = ScannedKeyboardKey(
                deviceID: nil,
                deviceName: nil,
                keyCode: customCode,
                hidUsage: HIDKeyMapping.hidUsage(forMacKeyCode: customCode),
                modifierRawValue: macro.customFunctionModifierRawValue,
                displayName: macro.formattedCustomFunctionKey
            )
        } else if let preset = macro.resolvedFunctionKey {
            draftFunctionKeySelectionByKeyboardID[device.id] = preset.rawValue
            scannedCustomFunctionKeysByKeyboardID.removeValue(forKey: device.id)
        } else {
            draftFunctionKeySelectionByKeyboardID[device.id] = KeyboardMacro.customFunctionKeyID
            scannedCustomFunctionKeysByKeyboardID.removeValue(forKey: device.id)
        }
        draftScriptCommandByKeyboardID[device.id] = macro.scriptCommand
        scanMessageByKeyboardID[device.id] = "正在编辑宏「\(macro.scopeDisplayName) · \(macro.keyDisplayName)」，修改后点击「保存」即可生效"
        scanMessageIsWarningByKeyboardID[device.id] = false
    }

    func cancelEditingMacro(for deviceID: String) {
        if activeScanTarget?.deviceID == deviceID {
            stopMacroScan(clearMessageFor: deviceID)
        }
        editingMacroIDByKeyboardID.removeValue(forKey: deviceID)
        scannedKeysByKeyboardID.removeValue(forKey: deviceID)
        scannedCustomFunctionKeysByKeyboardID.removeValue(forKey: deviceID)
        draftTargetAppBundleIDByKeyboardID[deviceID] = ""
        draftTargetAppNameByKeyboardID[deviceID] = ""
        draftOutputTextByKeyboardID[deviceID] = ""
        draftFunctionKeySelectionByKeyboardID[deviceID] = KeyboardMacro.customFunctionKeyID
        draftScriptCommandByKeyboardID[deviceID] = ""
        scanMessageByKeyboardID.removeValue(forKey: deviceID)
        scanMessageIsWarningByKeyboardID.removeValue(forKey: deviceID)
    }

    func addMacro(for device: KeyboardDeviceInfo, settings: VolleySettings, connectedIDs: Set<String>) {
        guard let scanned = scannedKeysByKeyboardID[device.id] else { return }
        let editingID = editingMacroIDByKeyboardID[device.id]
        let rawTargetBundleID = (draftTargetAppBundleIDByKeyboardID[device.id] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let targetBundleID: String? = rawTargetBundleID.isEmpty ? nil : rawTargetBundleID
        let targetAppName: String?
        if let targetBundleID {
            if let live = runningApps.first(where: { $0.bundleID.caseInsensitiveCompare(targetBundleID) == .orderedSame }) {
                targetAppName = live.displayName
            } else if let saved = draftTargetAppNameByKeyboardID[device.id], !saved.isEmpty {
                targetAppName = saved
            } else {
                targetAppName = targetBundleID
            }
        } else {
            targetAppName = nil
        }

        let actionType = draftActionTypeByKeyboardID[device.id] ?? .insertText
        let outputText = KeyboardMacro.clampedInsertText(draftOutputTextByKeyboardID[device.id] ?? "")
        let selectedFunctionKeyID = draftFunctionKeySelectionByKeyboardID[device.id] ?? KeyboardMacro.customFunctionKeyID
        let customScanned = scannedCustomFunctionKeysByKeyboardID[device.id]
        let scriptCommand = (draftScriptCommandByKeyboardID[device.id] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard canAddMacro(for: device.id) else { return }

        let isCustomFn = (actionType == .functionKey && selectedFunctionKeyID == KeyboardMacro.customFunctionKeyID)
        let macro = KeyboardMacro(
            id: editingID ?? UUID(),
            keyCode: scanned.keyCode,
            hidUsage: scanned.hidUsage,
            modifierRawValue: scanned.modifierRawValue,
            keyDisplayName: scanned.displayName,
            targetAppBundleID: targetBundleID,
            targetAppName: targetAppName,
            actionType: actionType,
            outputText: outputText,
            functionKeyID: selectedFunctionKeyID,
            customFunctionKeyCode: isCustomFn ? customScanned?.keyCode : nil,
            customFunctionModifierRawValue: isCustomFn ? (customScanned?.modifierRawValue ?? 0) : 0,
            customFunctionKeyDisplayName: isCustomFn ? customScanned?.displayName : nil,
            scriptCommand: scriptCommand
        )
        settings.addOrUpdateMacro(macro, for: device, connectedIDs: connectedIDs)
        editingMacroIDByKeyboardID.removeValue(forKey: device.id)
        scannedKeysByKeyboardID.removeValue(forKey: device.id)
        switch actionType {
        case .insertText:
            draftOutputTextByKeyboardID[device.id] = ""
        case .functionKey:
            if isCustomFn {
                scannedCustomFunctionKeysByKeyboardID.removeValue(forKey: device.id)
            }
        case .runScript:
            draftScriptCommandByKeyboardID[device.id] = ""
        }
        let summary = macro.actionSummary
        let preview = summary.count > 40 ? "\(summary.prefix(40))…" : summary
        let verb = editingID != nil ? "已更新宏" : "已添加宏"
        scanMessageByKeyboardID[device.id] = "\(verb)（\(macro.scopeDisplayName)）：\(macro.keyDisplayName) → [\(actionType.displayTitle)] \(preview)"
        scanMessageIsWarningByKeyboardID[device.id] = false
    }

    func browseScriptFile(for deviceID: String) {
        let panel = NSOpenPanel()
        panel.title = "选择脚本或应用程序"
        panel.message = "可选择 Shell/Python/AppleScript 脚本、可执行文件、应用程序（.app）或任意文件/文件夹"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false

        // If user already typed an existing path in the draft command, start in its parent folder
        if let existing = draftScriptCommandByKeyboardID[deviceID]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            let candidatePath = Self.extractPathHint(from: existing)
            if let candidatePath, FileManager.default.fileExists(atPath: candidatePath) {
                let url = URL(fileURLWithPath: candidatePath)
                panel.directoryURL = url.deletingLastPathComponent()
            }
        }

        guard panel.runModal() == .OK, let url = panel.url else { return }
        draftScriptCommandByKeyboardID[deviceID] = Self.buildShellCommand(for: url)
    }

    private static func extractPathHint(from command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let prefixes = ["open ", "/bin/zsh ", "/bin/bash ", "zsh ", "bash ", "sh ", "python3 ", "osascript "]
        var body = trimmed
        for prefix in prefixes where body.hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if (body.hasPrefix("'") && body.hasSuffix("'")) || (body.hasPrefix("\"") && body.hasSuffix("\"")) {
            body = String(body.dropFirst().dropLast())
        }
        body = body.replacingOccurrences(of: "\\ ", with: " ")
        return body.hasPrefix("/") ? body : nil
    }

    private static func shellQuoted(_ path: String) -> String {
        let safeSet = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./-+:@")
        if !path.isEmpty && path.unicodeScalars.allSatisfy({ safeSet.contains($0) }) {
            return path
        }
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    private static func buildShellCommand(for url: URL) -> String {
        let path = url.path
        let quoted = shellQuoted(path)
        let ext = url.pathExtension.lowercased()

        if ext == "app" {
            return "open \(quoted)"
        }
        if ext == "scpt" || ext == "applescript" {
            return "osascript \(quoted)"
        }

        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        if exists && isDir.boolValue {
            return "open \(quoted)"
        }

        let isExecutable = FileManager.default.isExecutableFile(atPath: path)
        switch ext {
        case "sh", "zsh", "command":
            return isExecutable ? quoted : "/bin/zsh \(quoted)"
        case "bash":
            return isExecutable ? quoted : "/bin/bash \(quoted)"
        case "py":
            return isExecutable ? quoted : "python3 \(quoted)"
        default:
            return isExecutable ? quoted : "open \(quoted)"
        }
    }

    func resetPressedKeys() {
        pressedKeyCodes.removeAll()
        pressedKeys.removeAll()
        maxSimultaneousInBurst = 0
    }
}

private struct SettingsRootView: View {
    @ObservedObject var settings: VolleySettings
    @ObservedObject var uiState: SettingsUIState
    @ObservedObject var lexiconManager: DomainLexiconManager
    @ObservedObject var englishLexiconManager: EnglishLexiconManager
    @ObservedObject var downloader: LLMModelDownloader
    @ObservedObject var serverManager: LocalLLMServerManager
    @ObservedObject var keyboardManager: KeyboardDeviceManager
    @ObservedObject var macroManager: MacroExecutionManager
    @ObservedObject var morseManager: MorseKeyerManager
    @FocusState private var focusedMacroTextDeviceID: String?

    var body: some View {
        TabView(selection: $uiState.selectedTab) {
            generalTab
                .tabItem {
                    Label("常规设置", systemImage: "gearshape")
                }
                .tag(0)

            layoutTab
                .tabItem {
                    Label(
                        settings.inputMode == .shuangpin ? "双拼布局" : "拼音布局",
                        systemImage: "keyboard"
                    )
                }
                .tag(1)

            lexiconTab
                .tabItem {
                    Label("词库管理", systemImage: "books.vertical")
                }
                .tag(2)

            aiCompletionTab
                .tabItem {
                    Label("AI 续写", systemImage: "sparkles")
                }
                .tag(3)

            keyboardAssignmentTab
                .tabItem {
                    Label("键盘分配", systemImage: "keyboard.badge.ellipsis")
                }
                .tag(4)

            aboutTab
                .tabItem {
                    Label("关于", systemImage: "info.circle")
                }
                .tag(5)
        }
        .padding(16)
        .frame(width: 620, height: 680)
        .onAppear {
            uiState.refreshLearnedCount()
            uiState.refreshRunningApps()
            keyboardManager.refreshPermissionAndDevices()
            macroManager.refreshPermissionAndTap()
        }
        .onChange(of: settings.inputMode) { _, newMode in
            if newMode != .shuangpin {
                uiState.chordTestResult = .idle
            }
        }
        .onChange(of: uiState.selectedTab) { _, newTab in
            if newTab != 4 {
                uiState.stopMacroScan()
            } else {
                uiState.refreshRunningApps()
                keyboardManager.refreshPermissionAndDevices()
                macroManager.refreshPermissionAndTap()
            }
        }
    }

    private var generalTab: some View {
        VStack(spacing: 8) {
            // Horizontally centered sliding segmented toggle: 双拼 | 拼音
            HStack {
                Spacer()
                Picker("输入模式", selection: $settings.inputMode) {
                    ForEach(VolleyInputMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
            }
            .padding(.top, 4)

            Form {
                if settings.inputMode == .shuangpin {
                    Section("并击输入（速录模式）") {
                        Toggle("启用声韵并击（同时按下声母与韵母，一击成音）", isOn: $settings.enableChordInput)
                        Toggle("并击容错重排（韵母先按下时自动纠正声韵顺序）", isOn: $settings.enableChordAutoReorder)
                            .disabled(!settings.enableChordInput)
                        Picker("并击判定窗口", selection: $settings.chordWindowMs) {
                            Text("40 ms（极速）").tag(40)
                            Text("55 ms（推荐）").tag(55)
                            Text("75 ms（宽松）").tag(75)
                            Text("100 ms（超宽）").tag(100)
                        }
                        .disabled(!settings.enableChordInput)
                    }
                }

            Section("词频调整记忆") {
                Toggle("启用词频调整记忆（优先推荐常用及最近选择的中/英文词）", isOn: $settings.enableUserLearning)
                Toggle("自动记忆连续选词组成的新词及多次输入的新英文词", isOn: $settings.enableAutoLearnPhrase)
                    .disabled(!settings.enableUserLearning)

                HStack {
                    Text("已记忆：中文 \(uiState.learnedCount) 条 · 英文 \(uiState.englishLearnedCount) 词（新词 \(uiState.englishCustomWordCount)）")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("刷新") {
                        uiState.refreshLearnedCount()
                    }
                    Button("清空记忆", role: .destructive) {
                        uiState.showResetConfirm = true
                    }
                    .disabled(uiState.learnedCount == 0 && uiState.englishLearnedCount == 0)
                }
            }

            Section("中英切换与英文输入") {
                Toggle("英文模式启用单词预测（输入 2 字母自动联想，按 Tab 补全）", isOn: $settings.enableEnglishPrediction)
                    .onChange(of: settings.enableEnglishPrediction) { _, enabled in
                        if !enabled {
                            EnglishPredictionPanelController.shared.hide()
                        }
                    }

                Toggle("在 IDE（IDEA / Xcode / VS Code 等）中透传 Tab 给编辑器", isOn: $settings.passThroughTabInIDEs)

                Picker("大小写键 (⇪) 行为", selection: $settings.capsLockBehavior) {
                    ForEach(CapsLockBehavior.allCases) { mode in
                        Text(mode.displayTitle).tag(mode)
                    }
                }

                Picker("切英文时未上屏拼音", selection: $settings.switchToEnglishCommitBehavior) {
                    ForEach(SwitchToEnglishCommitBehavior.allCases) { behavior in
                        Text(behavior.displayTitle).tag(behavior)
                    }
                }

                Toggle("同时允许单击 Shift 切换 Volley 中/英模式", isOn: $settings.enableShiftToggle)

                Toggle("启动速录时自动关闭系统「使用 ⇪ 键切换 ABC」", isOn: $settings.autoDisableSystemCapsLockSwitch)
                    .onChange(of: settings.autoDisableSystemCapsLockSwitch) { _, enabled in
                        if enabled {
                            SystemCapsLockSwitchManager.setSystemCapsLockSwitch(enabled: false)
                            uiState.systemCapsLockSwitchEnabled = SystemCapsLockSwitchManager.isSystemCapsLockSwitchEnabled
                        }
                    }

                Toggle("将 Volley 速录设为默认输入法（打开新应用或切换窗口时自动保持 Volley）", isOn: $settings.inheritInputSourceAcrossWindows)
                    .onChange(of: settings.inheritInputSourceAcrossWindows) { _, enabled in
                        if enabled {
                            DefaultInputSourceKeeper.shared.setVolleyAsDefaultNow()
                            uiState.systemPerDocumentInputEnabled = SystemPerDocumentInputManager.isPerDocumentInputEnabled
                        }
                    }

                Toggle("打字时防止误触快捷键（如 ⌃Space / 🌐）切回 ABC", isOn: $settings.preventAccidentalABCSwitch)

                HStack(spacing: 8) {
                    Circle()
                        .fill((uiState.systemCapsLockSwitchEnabled || uiState.systemPerDocumentInputEnabled) ? Color.orange : Color.green)
                        .frame(width: 7, height: 7)
                    Text(
                        uiState.systemPerDocumentInputEnabled
                            ? "系统「自动切换到文稿的输入法」处于开启状态，切换窗口可能被切回苹果 ABC"
                            : (uiState.systemCapsLockSwitchEnabled
                                ? "当前系统「⇪ 切换 ABC」处于开启状态，按 ⇪ 可能跳回苹果 ABC"
                                : "已将 Volley 速录设为默认输入法且关闭「⇪ 切换 ABC」，打开新应用自动保持 Volley")
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    if uiState.systemCapsLockSwitchEnabled || uiState.systemPerDocumentInputEnabled {
                        Button("立即关闭") {
                            if uiState.systemCapsLockSwitchEnabled {
                                SystemCapsLockSwitchManager.setSystemCapsLockSwitch(enabled: false)
                            }
                            if uiState.systemPerDocumentInputEnabled {
                                SystemPerDocumentInputManager.setPerDocumentInput(enabled: false)
                            }
                            uiState.refreshLearnedCount()
                        }
                        .controlSize(.small)
                    }
                    Button("键盘设置…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            }

            Section("候选栏显示") {
                Picker("每页候选词数量", selection: $settings.pageSize) {
                    ForEach(5...9, id: \.self) { count in
                        Text("\(count) 个").tag(count)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("切换中/英模式时显示浮动提示（中 / 英）", isOn: $settings.showModeHUD)
            }
        }
            .formStyle(.grouped)
        }
        .alert("确定清空所有词频记忆？", isPresented: $uiState.showResetConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                VolleyEngineProvider.shared.userDatabase?.clearAll()
                VolleyEngineProvider.shared.englishPredictor?.clearUserMemory()
                uiState.refreshLearnedCount()
            }
        } message: {
            Text("此操作会删除已学习的中/英文词频偏好与自造新词，系统内置词库不受影响。")
        }
    }

    @ViewBuilder
    private var layoutTab: some View {
        if settings.inputMode == .shuangpin {
            shuangpinLayoutTab
        } else {
            pinyinLayoutTab
        }
    }

    private var shuangpinLayoutTab: some View {
        let scheme = settings.shuangpinScheme
        let rows = scheme.keyboardRows

        return VStack(alignment: .leading, spacing: 11) {
            // Centered Shuangpin scheme selector dropdown
            HStack {
                Spacer()
                Picker("双拼方案", selection: $settings.shuangpinScheme) {
                    ForEach(ShuangpinScheme.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200)
                Spacer()
            }
            .padding(.top, 2)

            // Pure Chinese title below dropdown
            Text(scheme.chartTitle)
                .font(.headline)

            // Dynamic 3-row staggered ANSI keyboard chart with live key lighting
            HStack {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                        let stagger: CGFloat = rowIndex == 1 ? 13 : (rowIndex == 2 ? 36 : 0)
                        keyRow(row, indent: stagger)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.secondary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 0.6)
                )
                Spacer(minLength: 0)
            }

            // Scheme-specific reminders & notes
            VStack(alignment: .leading, spacing: 4) {
                ForEach(scheme.notes, id: \.self) { note in
                    Text("• \(note)")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, 4)

            Spacer(minLength: 4)

            // Chord support detection result (positioned between 特别提醒 and bottom prompt)
            chordStatusBanner
                .frame(maxWidth: .infinity)

            // Bottom prompt instruction
            Text("请同时按下两个字母键检查你的键盘是否支持并击")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 2)
        }
        .padding(.horizontal, 6)
    }

    private var pinyinLayoutTab: some View {
        let layout = settings.pinyinKeyboardLayout
        let rows = layout.keyboardRows

        return VStack(alignment: .leading, spacing: 11) {
            // Horizontally centered sliding segmented control: QWERTY | Dvorak | Colemak-DH
            HStack {
                Spacer()
                Picker("键盘布局", selection: $settings.pinyinKeyboardLayout) {
                    ForEach(PinyinKeyboardLayout.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
                Spacer()
            }
            .padding(.top, 2)

            Text(layout.chartTitle)
                .font(.headline)

            // Dynamic 3-row staggered ANSI 30-key keyboard chart (QWERTY / Dvorak / Colemak-DH)
            HStack {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                        let stagger: CGFloat = rowIndex == 1 ? 13 : (rowIndex == 2 ? 36 : 0)
                        pinyinKeyRow(row, indent: stagger)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.secondary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 0.6)
                )
                Spacer(minLength: 0)
            }

            // Layout notes
            VStack(alignment: .leading, spacing: 5) {
                ForEach(layout.notes, id: \.self) { note in
                    Text("• \(note)")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, 4)

            Spacer(minLength: 4)

            Text("按下键盘字母键可实时点亮对应键位（全拼模式无需并击）")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 2)
        }
        .padding(.horizontal, 6)
    }

    private func pinyinKeyRow(_ keys: [PinyinKeyCap], indent: CGFloat) -> some View {
        HStack(spacing: 4.5) {
            ForEach(keys) { cap in
                let isPressed = uiState.pressedKeyCodes.contains(cap.keyCode)
                VStack(spacing: 2) {
                    Text(cap.keyLabel)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(isPressed ? Color.white : .primary)
                    if cap.isHomeKey {
                        Capsule()
                            .fill(isPressed ? Color.white.opacity(0.85) : Color.accentColor.opacity(0.55))
                            .frame(width: 12, height: 2)
                    } else {
                        Color.clear.frame(width: 12, height: 2)
                    }
                }
                .frame(width: 44, height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isPressed ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            isPressed ? Color.white.opacity(0.7) : Color(nsColor: .separatorColor).opacity(0.6),
                            lineWidth: isPressed ? 1.2 : 0.7
                        )
                )
                .shadow(color: isPressed ? Color.accentColor.opacity(0.55) : .clear, radius: isPressed ? 5 : 0)
                .scaleEffect(isPressed ? 0.94 : 1.0)
                .animation(.easeOut(duration: 0.08), value: isPressed)
            }
        }
        .padding(.leading, indent)
    }

    @ViewBuilder
    private var chordStatusBanner: some View {
        switch uiState.chordTestResult {
        case .idle:
            Color.clear
                .frame(height: 44)

        case .supported:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                Text("支持速录")
                    .font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.green.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.green.opacity(0.35), lineWidth: 0.8)
            )
            .frame(minHeight: 44)

        case .notSupported:
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text("不支持速录")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.orange)

                Text("请使用全键无冲机械键盘，静电容键盘，磁轴键盘，光轴键盘。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.orange.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.orange.opacity(0.35), lineWidth: 0.8)
            )
            .frame(minHeight: 44)
        }
    }

    private func keyRow(_ keys: [ShuangpinKeyCap], indent: CGFloat) -> some View {
        HStack(spacing: 4.5) {
            ForEach(keys) { cap in
                let isPressed = uiState.pressedKeys.contains(cap.keyLabel)
                VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        Text(cap.keyLabel)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(isPressed ? Color.white : .primary)
                        Spacer(minLength: 0)
                        if !cap.initialBadge.isEmpty {
                            Text(cap.initialBadge)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(isPressed ? Color.white.opacity(0.92) : Color.accentColor)
                        }
                    }
                    Text(cap.finalsDisplay)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(isPressed ? Color.white.opacity(0.9) : .secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.75)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 5)
                .frame(width: 44, height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isPressed ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            isPressed ? Color.white.opacity(0.7) : Color(nsColor: .separatorColor).opacity(0.6),
                            lineWidth: isPressed ? 1.2 : 0.7
                        )
                )
                .shadow(color: isPressed ? Color.accentColor.opacity(0.55) : .clear, radius: isPressed ? 5 : 0)
                .scaleEffect(isPressed ? 0.94 : 1.0)
                .animation(.easeOut(duration: 0.08), value: isPressed)
            }
        }
        .padding(.leading, indent)
    }

    // MARK: - 词库管理 Tab

    private var lexiconTab: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Picker("词库语言", selection: $uiState.lexiconSubTab) {
                    Text("中文词库").tag(0)
                    Text("英文词库").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 220)
                Spacer()
            }
            .padding(.top, 4)
            .padding(.bottom, 6)

            if uiState.lexiconSubTab == 0 {
                chineseLexiconForm
            } else {
                englishLexiconForm
            }
        }
    }

    private var chineseLexiconForm: some View {
        let enabledCount = lexiconManager.enabledPackIDs.count
        let searchResults = lexiconManager.searchTerms(query: uiState.lexiconSearchQuery, limit: 15)

        return Form {
            Section("词库状态与检索") {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("已启用 \(enabledCount) 个扩展词库 · 共 \(lexiconManager.activeTermCount) 条领域词条")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("基础通用词库（47.5 万词条）始终内置常驻，领域词库开启后实时生效。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("全部开启") {
                        lexiconManager.enableAllBuiltIn()
                    }
                    .controlSize(.small)
                    Button("全部关闭") {
                        lexiconManager.disableAllBuiltIn()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                    TextField("搜索内置或已导入词条（支持汉字或拼音，如：投产比 / heci）…", text: $uiState.lexiconSearchQuery)
                        .textFieldStyle(.plain)
                    if !uiState.lexiconSearchQuery.isEmpty {
                        Button {
                            uiState.lexiconSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.7)
                )

                if !uiState.lexiconSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if searchResults.isEmpty {
                        Text("未在领域或自定义词库中匹配到「\(uiState.lexiconSearchQuery)」")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(searchResults.enumerated()), id: \.offset) { _, item in
                                HStack(spacing: 8) {
                                    Text(item.entry.word)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(item.entry.pinyin)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(item.packName)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("内置领域与互联网热词库（10 大领域）") {
                ForEach(lexiconManager.builtInPacks) { pack in
                    domainPackRow(pack)
                }
            }

            Section("加载本地自定义词库") {
                HStack(spacing: 8) {
                    Button {
                        uiState.importCustomLexiconFile(manager: lexiconManager)
                    } label: {
                        Label("加载词库文件…", systemImage: "square.and.arrow.down")
                    }

                    Button("打开词库目录") {
                        try? FileManager.default.createDirectory(
                            at: DomainLexiconManager.lexiconsDirectoryURL,
                            withIntermediateDirectories: true
                        )
                        NSWorkspace.shared.open(DomainLexiconManager.lexiconsDirectoryURL)
                    }
                    .controlSize(.small)

                    Spacer()
                }

                Text("支持导入 Rime `.dict.yaml`、制表符/逗号分隔（词语+拼音+权重）或纯中文词表（`.txt`，每行一词自动补全拼音），兼容 UTF-8 / GB18030。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let status = lexiconManager.lastStatusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                if let err = uiState.lexiconImportError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if lexiconManager.customPacks.isEmpty {
                    Text("暂未加载自定义词库，可点击上方「加载词库文件…」导入行业专有术语表。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(lexiconManager.customPacks) { pack in
                        domainPackRow(pack)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func domainPackRow(_ pack: DomainPackInfo) -> some View {
        let isOnBinding = Binding<Bool>(
            get: { lexiconManager.isEnabled(pack.id) },
            set: { lexiconManager.setEnabled(pack.id, enabled: $0) }
        )

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(lexiconManager.isEnabled(pack.id) ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1))
                    .frame(width: 30, height: 30)
                Image(systemName: pack.icon)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(lexiconManager.isEnabled(pack.id) ? Color.accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pack.name)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("\(pack.entryCount) 词")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
                Text(pack.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !pack.sampleWords.isEmpty {
                    Text("例：\(pack.sampleWords.joined(separator: "、"))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if !pack.isBuiltIn {
                Button(role: .destructive) {
                    lexiconManager.deleteCustomPack(id: pack.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.borderless)
                .help("移除此自定义词库")
            }

            Toggle("", isOn: isOnBinding)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    private var englishLexiconForm: some View {
        let enabledCount = englishLexiconManager.enabledPackIDs.count
        let searchResults = englishLexiconManager.searchTerms(query: uiState.englishLexiconSearchQuery, limit: 15)

        return Form {
            Section("英文预测词库状态与检索") {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("已启用 \(enabledCount) 个英文专业词库 · 共 \(englishLexiconManager.activeTermCount) 条专业词条")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("基础通用英文字典（1.6 万词）始终内置常驻，开启专业词库后在英文预测中优先推荐。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("全部开启") {
                        englishLexiconManager.enableAllBuiltIn()
                    }
                    .controlSize(.small)
                    Button("全部关闭") {
                        englishLexiconManager.disableAllBuiltIn()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                    TextField("搜索内置或已导入英文词条（如：SELECT / systemctl / println / ArrayList）…", text: $uiState.englishLexiconSearchQuery)
                        .textFieldStyle(.plain)
                    if !uiState.englishLexiconSearchQuery.isEmpty {
                        Button {
                            uiState.englishLexiconSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.7)
                )

                if !uiState.englishLexiconSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if searchResults.isEmpty {
                        Text("未在英文专业或自定义词库中匹配到「\(uiState.englishLexiconSearchQuery)」")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(searchResults.enumerated()), id: \.offset) { _, item in
                                HStack(spacing: 8) {
                                    Text(item.term)
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    Spacer()
                                    Text(item.packName)
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(Color.teal)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(Color.teal.opacity(0.13)))
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("内置开发与技术词库（\(englishLexiconManager.builtInPacks.count) 大专业词库）") {
                ForEach(englishLexiconManager.builtInPacks) { pack in
                    englishDomainPackRow(pack)
                }
            }

            Section("加载本地自定义英文词库") {
                HStack(spacing: 8) {
                    Button {
                        uiState.importCustomEnglishLexiconFile(manager: englishLexiconManager)
                    } label: {
                        Label("加载英文词库文件…", systemImage: "square.and.arrow.down")
                    }

                    Button("打开词库目录") {
                        try? FileManager.default.createDirectory(
                            at: EnglishLexiconManager.customLexiconsDirectoryURL,
                            withIntermediateDirectories: true
                        )
                        NSWorkspace.shared.open(EnglishLexiconManager.customLexiconsDirectoryURL)
                    }
                    .controlSize(.small)

                    Spacer()
                }

                Text("支持导入 `.txt` / `.tsv` / `.csv` 英文词表（每行一条关键字、SQL 语句、Shell 命令或代码片段，支持 `#` 注释），实时生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let status = englishLexiconManager.lastStatusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                if let err = uiState.englishLexiconImportError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if englishLexiconManager.customPacks.isEmpty {
                    Text("暂未加载自定义英文词库，可点击上方「加载英文词库文件…」导入其他语言或内部 API 词表。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    ForEach(englishLexiconManager.customPacks) { pack in
                        englishDomainPackRow(pack)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func englishDomainPackRow(_ pack: EnglishDomainPackInfo) -> some View {
        let isOnBinding = Binding<Bool>(
            get: { englishLexiconManager.isEnabled(pack.id) },
            set: { englishLexiconManager.setEnabled(pack.id, enabled: $0) }
        )

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(englishLexiconManager.isEnabled(pack.id) ? Color.teal.opacity(0.16) : Color.secondary.opacity(0.1))
                    .frame(width: 30, height: 30)
                Image(systemName: pack.icon)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(englishLexiconManager.isEnabled(pack.id) ? Color.teal : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pack.name)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("\(pack.entryCount) 词")
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
                Text(pack.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !pack.sampleWords.isEmpty {
                    Text("例：\(pack.sampleWords.joined(separator: "、"))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if !pack.isBuiltIn {
                Button(role: .destructive) {
                    englishLexiconManager.deleteCustomPack(id: pack.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.borderless)
                .help("移除此自定义英文词库")
            }

            Toggle("", isOn: isOnBinding)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    // MARK: - AI 续写 Tab

    private var aiCompletionTab: some View {
        // Touch storageRevision so SwiftUI immediately refreshes downloaded badges when files change
        let _ = downloader.storageRevision
        let hasActiveModel = settings.activeLLMModelURL != nil

        return Form {
            Section("本地 AI 整句补全 / 续写") {
                Toggle("启用本地 AI 续写（纯离线运行，数据绝不上传云端）", isOn: $settings.enableAICompletion)
                    .onChange(of: settings.enableAICompletion) { _, enabled in
                        if enabled, let url = settings.activeLLMModelURL {
                            serverManager.warmUp(modelURL: url)
                        } else if !enabled {
                            serverManager.stop()
                        }
                    }

                HStack(spacing: 8) {
                    Circle()
                        .fill(serverStatusDotColor)
                        .frame(width: 8, height: 8)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(hasActiveModel ? serverManager.state.displayText : "未就绪（请先下载或导入模型）")
                                .font(.system(size: 12.5, weight: .medium))
                            if let ms = serverManager.lastLatencyMs, serverManager.state == .ready {
                                Text("· 最近 \(ms) ms")
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("当前模型：\(settings.activeLLMModelDisplayName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if serverManager.state == .ready || serverManager.state == .starting {
                        Button("释放内存") {
                            serverManager.stop()
                        }
                        .controlSize(.small)
                    } else if let url = settings.activeLLMModelURL {
                        Button("预热引擎") {
                            serverManager.warmUp(modelURL: url)
                        }
                        .controlSize(.small)
                    }
                }

                if !serverManager.hasBundledRuntime {
                    Text("提示：当前应用包内未检测到 llama-server 运行时，请重新构建安装。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("模型管理（按需下载至本地，默认支持国内高速镜像）") {
                HStack {
                    Picker("下载源", selection: $settings.llmDownloadMirror) {
                        ForEach(LLMDownloadMirror.allCases) { mirror in
                            Text(mirror.displayName).tag(mirror)
                        }
                    }
                    .frame(maxWidth: 320)

                    Spacer()

                    Button("打开目录") {
                        try? LLMModelCatalog.ensureModelsDirectoryExists()
                        NSWorkspace.shared.open(LLMModelCatalog.modelsDirectoryURL)
                    }
                    .controlSize(.small)
                }

                ForEach(LLMModelCatalog.presets) { preset in
                    presetModelRow(preset)
                }

                // Custom local GGUF import row
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("自定义本地模型 (.gguf)")
                                    .font(.system(size: 12.5, weight: .semibold))
                                if settings.selectedLLMModelID == LLMModelCatalog.customModelID,
                                   settings.activeLLMModelURL != nil {
                                    Text("使用中")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Capsule().fill(Color.green.opacity(0.14)))
                                }
                            }
                            if !settings.customLLMModelPath.isEmpty {
                                Text(settings.customLLMModelPath)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            } else {
                                Text("支持导入任意本地 Q4/Q8 量化 GGUF 模型文件")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        if !settings.customLLMModelPath.isEmpty,
                           settings.selectedLLMModelID != LLMModelCatalog.customModelID,
                           LLMModelCatalog.isValidModelFile(at: URL(fileURLWithPath: settings.customLLMModelPath)) {
                            Button("选用") {
                                settings.selectedLLMModelID = LLMModelCatalog.customModelID
                                serverManager.stop()
                            }
                            .controlSize(.small)
                        }

                        Button("导入本地 .gguf…") {
                            uiState.chooseCustomGGUFModel(settings: settings, downloader: downloader)
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("触发与交互设置") {
                Picker("停顿触发延迟", selection: $settings.llmDebounceMs) {
                    Text("150 ms（灵敏）").tag(150)
                    Text("250 ms（推荐）").tag(250)
                    Text("400 ms（沉稳）").tag(400)
                }

                Picker("单次续写上限", selection: $settings.llmMaxChars) {
                    Text("8 字（短语）").tag(8)
                    Text("12 字（推荐）").tag(12)
                    Text("20 字（长句）").tag(20)
                }

                Picker("采纳快捷键", selection: $settings.llmAcceptKey) {
                    ForEach(LLMAcceptKey.allCases) { key in
                        Text(key.displayName).tag(key)
                    }
                }

                Picker("空闲自动释放内存", selection: $settings.llmIdleUnloadMinutes) {
                    Text("3 分钟").tag(3)
                    Text("5 分钟（推荐）").tag(5)
                    Text("15 分钟").tag(15)
                    Text("不自动释放").tag(0)
                }

                Text("说明：输入汉字后短暂静默自动预测续写，按 \(settings.llmAcceptKey.shortBadge) 一键上屏，按 Esc 或继续打字立即消失；密码框自动禁用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("续写效果测试") {
                HStack(spacing: 8) {
                    TextField("输入一段中文上文进行测试…", text: $uiState.aiTestPrompt)
                        .textFieldStyle(.roundedBorder)

                    Button(uiState.aiTestRunning ? "推理中…" : "测试续写") {
                        uiState.runAITest(settings: settings)
                    }
                    .disabled(uiState.aiTestRunning || !hasActiveModel)
                }

                if !uiState.aiTestOutput.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("续写结果：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(uiState.aiTestPrompt)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        + Text(uiState.aiTestOutput)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.accentColor)

                        Spacer()

                        if let ms = uiState.aiTestLatencyMs {
                            Text("\(ms) ms")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let err = uiState.aiTestError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var serverStatusDotColor: Color {
        guard settings.activeLLMModelURL != nil else { return .secondary }
        switch serverManager.state {
        case .stopped:
            return .secondary
        case .starting:
            return .orange
        case .ready:
            return .green
        case .error:
            return .red
        }
    }

    private func presetModelRow(_ preset: LLMModelPreset) -> some View {
        let isDownloaded = LLMModelCatalog.isDownloaded(preset)
        let isSelected = settings.selectedLLMModelID == preset.id
        let downloadProgress = downloader.activeDownloads[preset.id]
        let errorMsg = downloader.lastErrorByModelID[preset.id]

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(preset.name)
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(preset.badge)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                        Text(preset.sizeLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(preset.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if let progress = downloadProgress {
                    HStack(spacing: 6) {
                        ProgressView(value: progress.fractionCompleted)
                            .frame(width: 72)
                        Text("\(Int((progress.fractionCompleted * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 32, alignment: .trailing)
                        Button("取消") {
                            downloader.cancelDownload(modelID: preset.id)
                        }
                        .controlSize(.small)
                    }
                } else if isDownloaded {
                    HStack(spacing: 6) {
                        if isSelected {
                            Text("使用中")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.green.opacity(0.14)))
                        } else {
                            Button("选用") {
                                settings.selectedLLMModelID = preset.id
                                serverManager.stop()
                                if settings.enableAICompletion, let url = settings.activeLLMModelURL {
                                    serverManager.warmUp(modelURL: url)
                                }
                            }
                            .controlSize(.small)
                        }

                        Button(role: .destructive) {
                            if isSelected {
                                serverManager.stop()
                            }
                            downloader.deleteModel(preset)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        .help("删除本地模型文件")
                    }
                } else {
                    Button("下载") {
                        downloader.startDownload(preset: preset, mirror: settings.llmDownloadMirror)
                    }
                    .controlSize(.small)
                }
            }

            if let errorMsg {
                Text(errorMsg)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 键盘分配 Tab

    private var keyboardAssignmentTab: some View {
        let connected = keyboardManager.connectedKeyboards
        let connectedIDs = Set(connected.map(\.id))
        let macroKeyboards = connected.filter {
            settings.keyboardRole(for: $0, connectedIDs: connectedIDs) == .macro
        }
        let morseKeyboards = connected.filter {
            settings.keyboardRole(for: $0, connectedIDs: connectedIDs) == .morse
        }
        let disconnectedConfiguredProfiles = settings.keyboardProfiles.values
            .filter {
                !connectedIDs.contains($0.id)
                    && !VolleySettings.isBuiltInKeyboardProfile($0)
                    && ($0.role != .chinese || !$0.macros.isEmpty)
            }
            .sorted { $0.lastKnownName.localizedCaseInsensitiveCompare($1.lastKnownName) == .orderedAscending }

        return Form {
            Section("功能授权") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(keyboardManager.hasInputMonitoringPermission ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            keyboardManager.hasInputMonitoringPermission
                                ? "输入监控 · 已授权（已检测到 \(connected.count) 个键盘）"
                                : "输入监控 · 未授权"
                        )
                        .font(.system(size: 12.5, weight: .medium))

                        Text(
                            keyboardManager.hasInputMonitoringPermission
                                ? "已开启硬件级键盘区分：可同时让不同键盘分别输入中文、英文或触发宏。"
                                : "接入多个键盘时需授予「输入监控」权限以识别按键来源。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    if !keyboardManager.hasInputMonitoringPermission {
                        Button("请求权限") {
                            keyboardManager.requestInputMonitoringPermission()
                        }
                        .controlSize(.small)

                        Button("隐私设置…") {
                            keyboardManager.openInputMonitoringSettings()
                        }
                        .controlSize(.small)

                        Button("复制路径") {
                            uiState.copyToPasteboard(Bundle.main.bundlePath, label: " volley.app 路径")
                        }
                        .controlSize(.small)
                        .help("复制 volley.app 路径，在「+」弹窗按 ⌘⇧G 粘贴即可定位")
                    }
                }

                if !keyboardManager.hasInputMonitoringPermission {
                    HStack(spacing: 8) {
                        Text("若列表未自动出现 volley：点「复制路径」，在系统设置点「+」后按 ⌘⇧G 粘贴路径选中 volley.app 并开启开关，再点「重载输入法」。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("重载输入法") {
                            keyboardManager.relaunchInputMethod()
                        }
                        .controlSize(.mini)
                    }
                }

                HStack(spacing: 8) {
                    Circle()
                        .fill(macroManager.hasAccessibilityPermission ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            macroManager.hasAccessibilityPermission
                                ? "辅助功能 · 已授权（全局快捷键宏与功能键已就绪）"
                                : "辅助功能 · 未授权"
                        )
                        .font(.system(size: 12.5, weight: .medium))

                        Text(
                            macroManager.hasAccessibilityPermission
                                ? "支持全局拦截 ⌘+O 等组合键（不触发应用默认菜单）并模拟功能键。"
                                : "授予「辅助功能」后可全局拦截 ⌘+O 等组合键并支持模拟系统功能键。"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    if !macroManager.hasAccessibilityPermission {
                        Button("授权辅助功能") {
                            macroManager.requestAccessibilityPermission()
                        }
                        .controlSize(.small)

                        Button("系统设置…") {
                            macroManager.openAccessibilitySettings()
                        }
                        .controlSize(.small)

                        Button("复制路径") {
                            uiState.copyToPasteboard(Bundle.main.bundlePath, label: " volley.app 路径")
                        }
                        .controlSize(.small)
                        .help("复制 volley.app 路径，在「+」弹窗按 ⌘⇧G 粘贴即可定位")
                    }
                }

                if !macroManager.hasAccessibilityPermission {
                    HStack(spacing: 8) {
                        Text("若列表未出现 volley 或重编译后未生效：先移除旧条目，点「复制路径」，在系统设置点「+」后按 ⌘⇧G 粘贴路径选中 volley.app 并开启开关，再点「重载输入法」。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Button("重载输入法") {
                            keyboardManager.relaunchInputMethod()
                        }
                        .controlSize(.mini)
                    }
                }

                if let toast = uiState.copiedToast, !toast.isEmpty {
                    Text("\(toast)：\(Bundle.main.bundlePath)")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }

                if let execStatus = macroManager.lastExecutionStatus, !execStatus.isEmpty {
                    Text(execStatus)
                        .font(.caption)
                        .foregroundStyle(macroManager.lastExecutionIsError ? .red : .green)
                }
            }

            Section("已连接键盘（共 \(connected.count) 个）") {
                if connected.isEmpty {
                    Text("暂未检测到键盘设备，请确认键盘已连接并授予输入监控权限。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(connected) { device in
                        keyboardAssignmentRow(device, connectedIDs: connectedIDs)
                    }
                }
            }

            ForEach(macroKeyboards) { device in
                macroDefinitionSection(for: device, connectedIDs: connectedIDs, showDeviceSuffix: macroKeyboards.count > 1)
            }

            ForEach(morseKeyboards) { device in
                morseDefinitionSection(for: device, connectedIDs: connectedIDs, showDeviceSuffix: morseKeyboards.count > 1)
            }

            if !disconnectedConfiguredProfiles.isEmpty {
                Section("已保存但当前未连接的键盘") {
                    ForEach(disconnectedConfiguredProfiles) { profile in
                        HStack(spacing: 8) {
                            Image(systemName: "keyboard")
                                .foregroundStyle(.tertiary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.lastKnownName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 6) {
                                    Text(profile.role.displayTitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if !profile.macros.isEmpty {
                                        Text("· \(profile.macros.count) 条宏")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            Spacer()
                            Button(role: .destructive) {
                                settings.removeKeyboardProfile(forDeviceID: profile.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 11.5))
                            }
                            .buttonStyle(.borderless)
                            .help("移除此离线键盘记录")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func keyboardAssignmentRow(_ device: KeyboardDeviceInfo, connectedIDs: Set<String>) -> some View {
        let currentRole = settings.keyboardRole(for: device, connectedIDs: connectedIDs)
        let roleBinding = Binding<KeyboardInputRole>(
            get: { settings.keyboardRole(for: device, connectedIDs: connectedIDs) },
            set: { newRole in
                if uiState.scanningKeyboardID == device.id && newRole != .macro && newRole != .morse {
                    uiState.stopMacroScan(clearMessageFor: device.id)
                }
                if newRole != .macro, uiState.editingMacroIDByKeyboardID[device.id] != nil {
                    uiState.cancelEditingMacro(for: device.id)
                }
                if newRole != .morse {
                    MorseKeyerManager.shared.reset()
                }
                settings.setKeyboardRole(newRole, for: device, connectedIDs: connectedIDs)
            }
        )
        let macroCount = settings.macros(
            forDeviceID: device.id,
            vendorID: device.vendorID,
            productID: device.productID,
            connectedIDs: connectedIDs
        ).count
        let isRecentlyActive = (keyboardManager.lastActiveDeviceID == device.id)

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(roleIconTint(currentRole).opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: device.sfSymbolName)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(roleIconTint(currentRole))
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)

                    if isRecentlyActive {
                        Text("最近按键")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.green.opacity(0.14)))
                    }
                }

                HStack(spacing: 5) {
                    Text(device.transportDisplayName)
                    Text("·")
                    Text(device.hardwareCodeBadge)
                        .font(.caption.monospaced())
                    if currentRole == .macro {
                        Text("·")
                        Text("\(macroCount) 条宏")
                            .foregroundStyle(Color.accentColor)
                    } else if currentRole == .morse {
                        let mcfg = settings.morseConfig(for: device, connectedIDs: connectedIDs)
                        Text("·")
                        Text(mcfg.mode.displayTitle)
                            .foregroundStyle(.indigo)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            if device.isBuiltIn {
                HStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                    Text("默认输入（锁定）")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.secondary.opacity(0.10))
                )
                .help("内置键盘固定用于默认常规输入，不允许更改用途")
            } else {
                Picker("分配模式", selection: roleBinding) {
                    ForEach(KeyboardInputRole.allCases) { role in
                        Text(role.displayTitle).tag(role)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 126)
            }
        }
        .padding(.vertical, 2)
    }

    private func roleIconTint(_ role: KeyboardInputRole) -> Color {
        switch role {
        case .chinese:
            return .accentColor
        case .english:
            return .teal
        case .macro:
            return .purple
        case .morse:
            return .indigo
        }
    }

    private func morseDefinitionSection(
        for device: KeyboardDeviceInfo,
        connectedIDs: Set<String>,
        showDeviceSuffix: Bool
    ) -> some View {
        let config = settings.morseConfig(for: device, connectedIDs: connectedIDs)
        let modeBinding = Binding<MorseKeyerMode>(
            get: { settings.morseConfig(for: device, connectedIDs: connectedIDs).mode },
            set: { newMode in
                if uiState.scanningKeyboardID == device.id {
                    uiState.stopMacroScan(clearMessageFor: device.id)
                }
                MorseKeyerManager.shared.reset()
                settings.updateMorseConfig(for: device, connectedIDs: connectedIDs) { cfg in
                    cfg.mode = newMode
                }
            }
        )
        let freqBinding = Binding<Double>(
            get: { Double(settings.morseConfig(for: device, connectedIDs: connectedIDs).sidetoneFrequencyHz) },
            set: { newHz in
                let snapped = Int((newHz / 10.0).rounded()) * 10
                settings.updateMorseConfig(for: device, connectedIDs: connectedIDs) { cfg in
                    cfg.sidetoneFrequencyHz = min(2000, max(300, snapped))
                }
            }
        )
        let speedBinding = Binding<Double>(
            get: { Double(settings.morseConfig(for: device, connectedIDs: connectedIDs).speedWPM) },
            set: { newWPM in
                settings.updateMorseConfig(for: device, connectedIDs: connectedIDs) { cfg in
                    cfg.speedWPM = Int(newWPM.rounded())
                }
            }
        )

        let statusMsg = uiState.scanMessageByKeyboardID[device.id]
        let statusIsWarn = uiState.scanMessageIsWarningByKeyboardID[device.id] ?? false
        let sectionTitle = showDeviceSuffix
            ? "摩尔斯码设置 — \(device.displayName)"
            : "摩尔斯码设置（\(device.displayName)）"

        return Section(sectionTitle) {
            VStack(alignment: .leading, spacing: 11) {
                // Mode selector: 手动键 | 自动键
                HStack(spacing: 8) {
                    Text("电键模式")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)

                    Picker("电键模式", selection: modeBinding) {
                        ForEach(MorseKeyerMode.allCases) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 190)

                    Spacer()
                }

                if config.mode == .straight {
                    // 手动键：定义按键（扫描）
                    morseKeyScanRow(
                        label: "定义按键",
                        scanButtonTitle: "开始扫描",
                        binding: config.straightKey,
                        target: .morseStraightKey(deviceID: device.id),
                        device: device
                    )
                } else {
                    // 自动键：点键扫描 + 划键扫描 + 速度 5~30
                    morseKeyScanRow(
                        label: "点键 (·)",
                        scanButtonTitle: "点键扫描",
                        binding: config.dotKey,
                        target: .morseDotKey(deviceID: device.id),
                        device: device
                    )

                    morseKeyScanRow(
                        label: "划键 (−)",
                        scanButtonTitle: "划键扫描",
                        binding: config.dashKey,
                        target: .morseDashKey(deviceID: device.id),
                        device: device
                    )

                    HStack(spacing: 8) {
                        Text("速度")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)

                        Slider(value: speedBinding, in: 5...30, step: 1)

                        Text("\(config.speedWPM) WPM")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                            .frame(width: 62, alignment: .trailing)
                    }
                }

                // 拍频 300~2000Hz（手动键与自动键共用；不传 step 以避免 macOS NSSlider 渲染 171 个刻度汇聚成横线）
                HStack(spacing: 8) {
                    Text("拍频")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)

                    Slider(value: freqBinding, in: 300...2000)

                    Text("\(config.sidetoneFrequencyHz) Hz")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                        .frame(width: 62, alignment: .trailing)

                    Button {
                        MorseAudioSidetone.shared.playPreviewTone(frequencyHz: config.sidetoneFrequencyHz)
                    } label: {
                        Image(systemName: "speaker.wave.2")
                            .font(.system(size: 11.5))
                    }
                    .controlSize(.small)
                    .help("试听当前拍频侧音")
                }

                if let statusMsg, !statusMsg.isEmpty {
                    Text(statusMsg)
                        .font(.caption)
                        .foregroundStyle(statusIsWarn ? .orange : Color.accentColor)
                }

                Divider()

                // Live keying preview bar
                HStack(spacing: 8) {
                    Text("实时译码")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)

                    if !morseManager.livePatternVisual.isEmpty {
                        HStack(spacing: 5) {
                            Text(morseManager.livePatternVisual)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(.indigo)
                            if !morseManager.liveDecodedCandidate.isEmpty {
                                Text("→ \(morseManager.liveDecodedCandidate)")
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.green)
                            }
                        }
                    } else if !morseManager.recentDecodedText.isEmpty {
                        Text(morseManager.recentDecodedText)
                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    } else {
                        Text(
                            config.mode == .straight
                                ? "按下已定义的电键拍发（短按点 ·，长按划 −），松开停顿后自动上屏对应字符"
                                : "按点键发点（·）、按划键发划（−），同时按住自动交替发报并译码上屏"
                        )
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    }

                    Spacer()

                    if !morseManager.recentDecodedText.isEmpty {
                        Button("清空") {
                            morseManager.reset(clearRecentText: true)
                        }
                        .controlSize(.mini)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func morseKeyScanRow(
        label: String,
        scanButtonTitle: String,
        binding: MorseKeyBinding?,
        target: SettingsUIState.KeyScanTarget,
        device: KeyboardDeviceInfo
    ) -> some View {
        let isScanningThis = (uiState.activeScanTarget == target)
        let liveMods = keyboardManager.liveScanningModifiers.union(uiState.localLiveScanModifiers)
        let liveModTokens = HIDKeyMapping.modifierTokens(for: liveMods)

        return HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .leading)

            if isScanningThis {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    if !liveModTokens.isEmpty {
                        KeyShortcutBadgesView(tokens: liveModTokens, isHighlighted: true)
                        Text("+ …")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("请按下按键…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.accentColor.opacity(0.55), lineWidth: 1)
                )
            } else if let binding {
                let tokens = HIDKeyMapping.shortcutTokens(
                    keyCode: binding.keyCode,
                    modifierRawValue: binding.modifierRawValue,
                    hidUsage: binding.hidUsage
                )
                HStack(spacing: 6) {
                    KeyShortcutBadgesView(tokens: tokens, isHighlighted: true)
                    if tokens.contains(where: { $0.sfSymbol != nil }) {
                        Text(
                            HIDKeyMapping.formatReadableShortcut(
                                keyCode: binding.keyCode,
                                modifierRawValue: binding.modifierRawValue,
                                hidUsage: binding.hidUsage
                            )
                        )
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("未扫描")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.secondary.opacity(0.08))
                    )
            }

            Spacer()

            if isScanningThis {
                Button("停止扫描") {
                    uiState.stopMacroScan(clearMessageFor: device.id)
                }
                .controlSize(.small)
            } else {
                Button {
                    uiState.startKeyScan(target: target, device: device)
                } label: {
                    Label(binding == nil ? scanButtonTitle : "重新扫描", systemImage: "dot.radiowaves.left.and.right")
                }
                .controlSize(.small)
            }
        }
    }

    private func macroDefinitionSection(
        for device: KeyboardDeviceInfo,
        connectedIDs: Set<String>,
        showDeviceSuffix: Bool
    ) -> some View {
        let isScanningThis = (uiState.activeScanTarget == .macroTrigger(deviceID: device.id))
        let isScanningCustomFn = (uiState.activeScanTarget == .macroCustomFunctionKey(deviceID: device.id))
        let editingMacroID = uiState.editingMacroIDByKeyboardID[device.id]
        let isEditingMacro = (editingMacroID != nil)
        let scannedKey = uiState.scannedKeysByKeyboardID[device.id]
        let scannedCustomFnKey = uiState.scannedCustomFunctionKeysByKeyboardID[device.id]
        let liveMods = keyboardManager.liveScanningModifiers.union(uiState.localLiveScanModifiers)
        let liveModTokens = HIDKeyMapping.modifierTokens(for: liveMods)

        let selectedTargetAppID = uiState.draftTargetAppBundleIDByKeyboardID[device.id] ?? ""
        let targetAppBinding = Binding<String>(
            get: { uiState.draftTargetAppBundleIDByKeyboardID[device.id] ?? "" },
            set: { newBundleID in
                uiState.draftTargetAppBundleIDByKeyboardID[device.id] = newBundleID
                if let match = uiState.runningApps.first(where: { $0.bundleID == newBundleID }) {
                    uiState.draftTargetAppNameByKeyboardID[device.id] = match.displayName
                } else if newBundleID.isEmpty {
                    uiState.draftTargetAppNameByKeyboardID[device.id] = ""
                }
            }
        )
        let pickerApps: [RunningAppOption] = {
            var list = uiState.runningApps
            if !selectedTargetAppID.isEmpty,
               !list.contains(where: { $0.bundleID.caseInsensitiveCompare(selectedTargetAppID) == .orderedSame }) {
                let savedName = uiState.draftTargetAppNameByKeyboardID[device.id]
                let label = (savedName?.isEmpty == false) ? "\(savedName!)（未运行）" : "\(selectedTargetAppID)（未运行）"
                list.insert(RunningAppOption(bundleID: selectedTargetAppID, displayName: label), at: 0)
            }
            return list
        }()

        let actionTypeBinding = Binding<MacroActionType>(
            get: { uiState.draftActionTypeByKeyboardID[device.id] ?? .insertText },
            set: { newType in
                uiState.draftActionTypeByKeyboardID[device.id] = newType
                if newType != .functionKey, uiState.activeScanTarget == .macroCustomFunctionKey(deviceID: device.id) {
                    uiState.stopMacroScan(clearMessageFor: device.id)
                }
            }
        )
        let currentActionType = uiState.draftActionTypeByKeyboardID[device.id] ?? .insertText

        let draftTextBinding = Binding<String>(
            get: { uiState.draftOutputTextByKeyboardID[device.id] ?? "" },
            set: { newValue in
                uiState.draftOutputTextByKeyboardID[device.id] = KeyboardMacro.clampedInsertText(newValue)
            }
        )
        let draftTextCount = (uiState.draftOutputTextByKeyboardID[device.id] ?? "").count
        let currentFunctionKeySelection = uiState.draftFunctionKeySelectionByKeyboardID[device.id] ?? KeyboardMacro.customFunctionKeyID
        let draftFunctionKeySelectionBinding = Binding<String>(
            get: { uiState.draftFunctionKeySelectionByKeyboardID[device.id] ?? KeyboardMacro.customFunctionKeyID },
            set: { newValue in
                uiState.draftFunctionKeySelectionByKeyboardID[device.id] = newValue
                if newValue != KeyboardMacro.customFunctionKeyID,
                   uiState.activeScanTarget == .macroCustomFunctionKey(deviceID: device.id) {
                    uiState.stopMacroScan(clearMessageFor: device.id)
                }
            }
        )
        let draftScriptBinding = Binding<String>(
            get: { uiState.draftScriptCommandByKeyboardID[device.id] ?? "" },
            set: { uiState.draftScriptCommandByKeyboardID[device.id] = $0 }
        )

        let macros = settings.macros(
            forDeviceID: device.id,
            vendorID: device.vendorID,
            productID: device.productID,
            connectedIDs: connectedIDs
        )
        let statusMsg = uiState.scanMessageByKeyboardID[device.id]
        let statusIsWarn = uiState.scanMessageIsWarningByKeyboardID[device.id] ?? false
        let sectionTitle = showDeviceSuffix
            ? "定义宏命令 — \(device.displayName)"
            : "定义宏命令（\(device.displayName)）"

        return Section(sectionTitle) {
            // Add macro editor block
            VStack(alignment: .leading, spacing: 10) {
                // Row 0: Target application scope selector (全局 or specific running app)
                HStack(spacing: 8) {
                    Text("生效应用")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)

                    Picker("生效应用", selection: targetAppBinding) {
                        Text("全局（所有应用）").tag("")
                        if !pickerApps.isEmpty {
                            Divider()
                            ForEach(pickerApps) { app in
                                Text(app.displayName).tag(app.bundleID)
                            }
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(maxWidth: 270, alignment: .leading)

                    Button {
                        uiState.refreshRunningApps()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("刷新当前已启动的应用列表")

                    Spacer()
                }

                // Row 1: Key scanner with control-key SF Symbol icons
                HStack(spacing: 8) {
                    Text("触发按键")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)

                    if isScanningThis {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            if !liveModTokens.isEmpty {
                                KeyShortcutBadgesView(tokens: liveModTokens, isHighlighted: true)
                                Text("+ …")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                            } else {
                                Text("请按键或组合键…")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.accentColor.opacity(0.10))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.accentColor.opacity(0.55), lineWidth: 1)
                        )
                    } else if let scannedKey {
                        let tokens = HIDKeyMapping.shortcutTokens(
                            keyCode: scannedKey.keyCode,
                            modifierRawValue: scannedKey.modifierRawValue,
                            hidUsage: scannedKey.hidUsage
                        )
                        HStack(spacing: 6) {
                            KeyShortcutBadgesView(tokens: tokens, isHighlighted: true)
                            if tokens.contains(where: { $0.sfSymbol != nil }) {
                                Text(
                                    HIDKeyMapping.formatReadableShortcut(
                                        keyCode: scannedKey.keyCode,
                                        modifierRawValue: scannedKey.modifierRawValue,
                                        hidUsage: scannedKey.hidUsage
                                    )
                                )
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("未扫描")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.secondary.opacity(0.08))
                            )
                    }

                    Spacer()

                    if isScanningThis {
                        Button("停止扫描") {
                            uiState.stopMacroScan(clearMessageFor: device.id)
                        }
                        .controlSize(.small)
                    } else {
                        Button {
                            uiState.startMacroScan(for: device)
                        } label: {
                            Label(scannedKey == nil ? "开始扫描" : "重新扫描", systemImage: "dot.radiowaves.left.and.right")
                        }
                        .controlSize(.small)
                    }
                }

                // Row 2: Event type selector (输入文本 / 功能键 / 运行脚本)
                HStack(spacing: 8) {
                    Text("触发事件")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 56, alignment: .leading)

                    Picker("触发事件", selection: actionTypeBinding) {
                        ForEach(MacroActionType.allCases) { type in
                            Text(type.displayTitle).tag(type)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 270)

                    Spacer()
                }

                // Row 3: Event-specific payload editor + Add button
                HStack(spacing: 8) {
                    switch currentActionType {
                    case .insertText:
                        Text("输出文本")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)

                        TextField("", text: draftTextBinding)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedMacroTextDeviceID, equals: device.id)

                        Button {
                            focusedMacroTextDeviceID = device.id
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                NSApp.orderFrontCharacterPalette(nil)
                            }
                        } label: {
                            Image(systemName: "face.smiling")
                                .font(.system(size: 13.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("插入表情符号与 Unicode 字符")

                        Text("\(draftTextCount)/\(KeyboardMacro.maxInsertTextLength)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(draftTextCount >= KeyboardMacro.maxInsertTextLength ? .orange : .secondary)
                            .frame(minWidth: 42, alignment: .trailing)

                    case .functionKey:
                        Text("功能按键")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)

                        Picker("功能按键", selection: draftFunctionKeySelectionBinding) {
                            Text("自定义（扫描一组按键）").tag(KeyboardMacro.customFunctionKeyID)
                            Divider()
                            ForEach(MacroFunctionKey.allCases) { fnKey in
                                Text(fnKey.displayTitle).tag(fnKey.rawValue)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    case .runScript:
                        Text("运行脚本")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)

                        TextField("", text: draftScriptBinding, prompt: Text("例如：/path/to/script.sh 或 open /Applications/Safari.app"))
                            .labelsHidden()
                            .font(.system(size: 12, design: .monospaced))
                            .textFieldStyle(.roundedBorder)

                        Button("浏览…") {
                            uiState.browseScriptFile(for: device.id)
                        }
                        .controlSize(.regular)
                        .help("选择本地脚本、可执行文件或应用程序（.app）")
                    }

                    if isEditingMacro {
                        Button("取消") {
                            uiState.cancelEditingMacro(for: device.id)
                        }
                        .controlSize(.regular)
                    }

                    Button(isEditingMacro ? "保存" : "添加") {
                        uiState.addMacro(for: device, settings: settings, connectedIDs: connectedIDs)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .disabled(!uiState.canAddMacro(for: device.id))
                }

                if currentActionType == .functionKey && currentFunctionKeySelection == KeyboardMacro.customFunctionKeyID {
                    HStack(spacing: 8) {
                        Text("输出按键")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)

                        if isScanningCustomFn {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                if !liveModTokens.isEmpty {
                                    KeyShortcutBadgesView(tokens: liveModTokens, isHighlighted: true)
                                    Text("+ …")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                } else {
                                    Text("请按下要输出的按键或组合键…")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.accentColor.opacity(0.55), lineWidth: 1)
                            )
                        } else if let scannedCustomFnKey {
                            let customTokens = HIDKeyMapping.shortcutTokens(
                                keyCode: scannedCustomFnKey.keyCode,
                                modifierRawValue: scannedCustomFnKey.modifierRawValue,
                                hidUsage: scannedCustomFnKey.hidUsage
                            )
                            HStack(spacing: 6) {
                                KeyShortcutBadgesView(tokens: customTokens, isHighlighted: true)
                                if customTokens.contains(where: { $0.sfSymbol != nil }) {
                                    Text(
                                        HIDKeyMapping.formatReadableShortcut(
                                            keyCode: scannedCustomFnKey.keyCode,
                                            modifierRawValue: scannedCustomFnKey.modifierRawValue,
                                            hidUsage: scannedCustomFnKey.hidUsage
                                        )
                                    )
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text("未扫描")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(Color.secondary.opacity(0.08))
                                )
                        }

                        Spacer()

                        if isScanningCustomFn {
                            Button("停止扫描") {
                                uiState.stopMacroScan(clearMessageFor: device.id)
                            }
                            .controlSize(.small)
                        } else {
                            Button {
                                uiState.startKeyScan(
                                    target: .macroCustomFunctionKey(deviceID: device.id),
                                    device: device
                                )
                            } label: {
                                Label(
                                    scannedCustomFnKey == nil ? "扫描按键" : "重新扫描",
                                    systemImage: "dot.radiowaves.left.and.right"
                                )
                            }
                            .controlSize(.small)
                        }
                    }

                    Text("可在任意键盘上按下要输出的按键或组合键（如 ⌘⇧P、⌃⇥）；也可直接在上方下拉列表选择预设功能键。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if currentActionType == .runScript {
                    Text("使用 /bin/zsh -c 在后台执行，可点击「浏览…」直接选择脚本或 .app 应用，也支持手动输入 Shell 命令、管道与重定向。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let statusMsg, !statusMsg.isEmpty {
                    Text(statusMsg)
                        .font(.caption)
                        .foregroundStyle(statusIsWarn ? .orange : Color.accentColor)
                }
            }
            .padding(.vertical, 2)

            // Configured macros list
            if macros.isEmpty {
                Text("暂无宏命令。点击「开始扫描」按下目标按键（支持 ⌘/⌥/⌃/⇧ 组合键），选择事件并填写内容后点击「添加」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(macros) { macro in
                    let tokens = HIDKeyMapping.shortcutTokens(
                        keyCode: macro.keyCode,
                        modifierRawValue: macro.modifierRawValue,
                        hidUsage: macro.hidUsage
                    )
                    HStack(spacing: 8) {
                        Text(macro.scopeDisplayName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(macro.isGlobalScope ? Color.secondary : Color.teal)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    macro.isGlobalScope
                                        ? Color.secondary.opacity(0.12)
                                        : Color.teal.opacity(0.14)
                                )
                            )
                            .lineLimit(1)

                        KeyShortcutBadgesView(tokens: tokens, isHighlighted: false)

                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.tertiary)

                        Label(macro.actionType.displayTitle, systemImage: macro.actionType.sfSymbolName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(macroActionBadgeColor(macro.actionType))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(macroActionBadgeColor(macro.actionType).opacity(0.13))
                            )

                        Text(macro.actionSummary)
                            .font(
                                macro.actionType == .runScript
                                    ? .system(size: 11.5, design: .monospaced)
                                    : .system(size: 12.5)
                            )
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .help(macro.actionSummary)

                        Spacer(minLength: 8)

                        if macro.actionType == .runScript {
                            Button {
                                macroManager.execute(macro: macro, bypassDedup: true)
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.green)
                            }
                            .buttonStyle(.borderless)
                            .help("立即测试运行此脚本")
                        }

                        let isEditingThisRow = (editingMacroID == macro.id)
                        Button {
                            if isEditingThisRow {
                                uiState.cancelEditingMacro(for: device.id)
                            } else {
                                uiState.beginEditingMacro(macro, for: device)
                            }
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 11.5))
                                .foregroundStyle(isEditingThisRow ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(isEditingThisRow ? "取消编辑此宏命令" : "编辑此宏命令")

                        Button(role: .destructive) {
                            if isEditingThisRow {
                                uiState.cancelEditingMacro(for: device.id)
                            }
                            settings.deleteMacro(id: macro.id, for: device, connectedIDs: connectedIDs)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11.5))
                        }
                        .buttonStyle(.borderless)
                        .help("删除此宏命令")
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func macroActionBadgeColor(_ actionType: MacroActionType) -> Color {
        switch actionType {
        case .insertText:
            return .blue
        case .functionKey:
            return .purple
        case .runScript:
            return .orange
        }
    }

    private var aboutTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Volley 速录输入法")
                    .font(.system(size: 18, weight: .bold))
                Text("v1.0")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule().fill(Color.secondary.opacity(0.14))
                    )
                Spacer()
                if let toast = uiState.copiedToast {
                    Text(toast)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                }
            }

            // Polished story copy (no em-dashes, generous character/line/paragraph spacing)
            VStack(alignment: .leading, spacing: 12) {
                Text("Volley 速录输入法由 netkiller（陈景峰）倾力打造，是一款极具颠覆性的创新中文输入法。")
                Text("它的设计灵感源自专业“速录机”。速录机之所以能够实现极速录入，核心在于其并击原理：同时按下多个按键，让声母与韵母同步触发，一次并击即可完成一个汉字的输入。过去受限于传统薄膜键盘的硬件特性，无法同时识别多键信号，普通键盘难以实现并击；而如今苹果键盘和全键无冲机械键盘的普及，让系统能够精准捕捉同时按下的一组按键，使在日常键盘上实现速录并击成为可能。")
                Text("由此诞生了 Volley 速录输入法。“Volley”原意为“万箭齐发”，你可以同时按下声母与韵母，一击成字，让双拼输入效率瞬间翻倍。不妨现在就切到 Volley 速录，试着双手同时按下 N+I 再同时按下 H+K（你好），或者 V+S + G+O（中国）、B+Z + J+;（北京），感受一下「万箭齐发」的并击手感！")
                Text("一点小小不足：当声母与韵母恰好落在同一只手的键区时，个别组合并击起来会略显别扭，例如“景”（J+;）等键位。好在 Volley 同时兼容并击与常规顺打，遇到同手不便并击的组合时顺次敲击即可，依然流畅自然。")
            }
            .font(.system(size: 13))
            .tracking(0.6)
            .lineSpacing(6)
            .foregroundStyle(.primary.opacity(0.92))
            .fixedSize(horizontal: false, vertical: true)

            Divider()

            // Bottom section: Contact links on the left + QR appreciation card on the right
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    contactLinkRow(
                        icon: AnyView(Image(systemName: "globe").foregroundStyle(.blue)),
                        label: "网站",
                        value: "https://www.netkiller.cn",
                        urlString: "https://www.netkiller.cn"
                    )
                    contactLinkRow(
                        icon: AnyView(GitHubMarkIcon().frame(width: 14, height: 14).foregroundStyle(.primary)),
                        label: "GitHub",
                        value: "https://github.com/netkiller/volley",
                        urlString: "https://github.com/netkiller/volley"
                    )
                    contactCopyRow(
                        icon: AnyView(Image(systemName: "phone.fill").foregroundStyle(.teal)),
                        label: "手机",
                        value: "13113668890"
                    )
                    contactCopyRow(
                        icon: AnyView(Image(systemName: "message.fill").foregroundStyle(.green)),
                        label: "微信",
                        value: "13113668890"
                    )
                    contactLinkRow(
                        icon: AnyView(Image(systemName: "envelope.fill").foregroundStyle(.orange)),
                        label: "邮箱",
                        value: "netkiller@me.com",
                        urlString: "mailto:netkiller@me.com"
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let qrImage = loadAboutImage() {
                    Image(nsImage: qrImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 164, height: 164)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.8)
                        )
                        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
    }

    private func contactLinkRow(icon: AnyView, label: String, value: String, urlString: String) -> some View {
        HStack(spacing: 8) {
            icon
                .font(.system(size: 13))
                .frame(width: 18, alignment: .center)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            Button {
                if let url = URL(string: urlString) {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text(value)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
    }

    private func contactCopyRow(icon: AnyView, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            icon
                .font(.system(size: 13))
                .frame(width: 18, alignment: .center)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            Button {
                uiState.copyToPasteboard(value, label: label)
            } label: {
                HStack(spacing: 4) {
                    Text(value)
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.primary)
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
            .help("点击复制\(label)")
            .onHover { hovering in
                if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
        }
    }

    private func loadAboutImage() -> NSImage? {
        let bundle = Bundle.main
        if let url = bundle.url(forResource: "about_photo", withExtension: "jpg")
            ?? bundle.url(forResource: "about_photo", withExtension: "jpg", subdirectory: "Resources") {
            return NSImage(contentsOf: url)
        }
        return nil
    }
}

/// Renders a scanned key or macro shortcut as visual macOS keycaps, using SF Symbol icons
/// for control/modifier keys (Command, Option, Control, Shift, CapsLock, Return, Delete, Esc, Arrows, etc.).
private struct KeyShortcutBadgesView: View {
    let tokens: [KeyCapToken]
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { idx, token in
                if idx > 0 {
                    Text("+")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 2.5) {
                    if let symbol = token.sfSymbol {
                        Image(systemName: symbol)
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    if let label = token.label, !label.isEmpty {
                        Text(label)
                            .font(.system(size: token.sfSymbol == nil ? 11.5 : 9.5, weight: .semibold, design: .monospaced))
                    }
                }
                .foregroundStyle(isHighlighted ? Color.accentColor : .primary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .frame(minWidth: 24, minHeight: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isHighlighted ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(
                            isHighlighted ? Color.accentColor.opacity(0.5) : Color(nsColor: .separatorColor).opacity(0.75),
                            lineWidth: 0.85
                        )
                )
                .help(token.tooltip)
            }
        }
    }
}

/// Minimal vector GitHub Octocat silhouette for crisp Retina rendering.
private struct GitHubMarkIcon: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let s = min(w, h) / 24.0
            let ox = (w - 24 * s) / 2
            let oy = (h - 24 * s) / 2

            var path = Path()
            path.addEllipse(in: CGRect(x: ox + 2 * s, y: oy + 2 * s, width: 20 * s, height: 20 * s))
            context.fill(path, with: .foreground)

            var inner = Path()
            inner.move(to: CGPoint(x: ox + 9.5 * s, y: oy + 21.2 * s))
            inner.addLine(to: CGPoint(x: ox + 9.5 * s, y: oy + 17.5 * s))
            inner.addCurve(
                to: CGPoint(x: ox + 6.5 * s, y: oy + 15.8 * s),
                control1: CGPoint(x: ox + 8.0 * s, y: oy + 17.8 * s),
                control2: CGPoint(x: ox + 7.2 * s, y: oy + 16.5 * s)
            )
            inner.addCurve(
                to: CGPoint(x: ox + 9.2 * s, y: oy + 15.2 * s),
                control1: CGPoint(x: ox + 7.5 * s, y: oy + 15.5 * s),
                control2: CGPoint(x: ox + 8.5 * s, y: oy + 15.8 * s)
            )
            inner.addCurve(
                to: CGPoint(x: ox + 7.2 * s, y: oy + 11.2 * s),
                control1: CGPoint(x: ox + 7.6 * s, y: oy + 14.5 * s),
                control2: CGPoint(x: ox + 7.2 * s, y: oy + 13.0 * s)
            )
            inner.addLine(to: CGPoint(x: ox + 7.8 * s, y: oy + 8.0 * s))
            inner.addLine(to: CGPoint(x: ox + 10.2 * s, y: oy + 9.4 * s))
            inner.addLine(to: CGPoint(x: ox + 13.8 * s, y: oy + 9.4 * s))
            inner.addLine(to: CGPoint(x: ox + 16.2 * s, y: oy + 8.0 * s))
            inner.addLine(to: CGPoint(x: ox + 16.8 * s, y: oy + 11.2 * s))
            inner.addCurve(
                to: CGPoint(x: ox + 14.5 * s, y: oy + 15.2 * s),
                control1: CGPoint(x: ox + 16.8 * s, y: oy + 13.0 * s),
                control2: CGPoint(x: ox + 16.2 * s, y: oy + 14.5 * s)
            )
            inner.addLine(to: CGPoint(x: ox + 14.5 * s, y: oy + 21.2 * s))
            inner.closeSubpath()

            context.blendMode = .destinationOut
            context.fill(inner, with: .color(.black))
        }
        .compositingGroup()
    }
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()

    private static let ansiKeyCodeToLabel: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 41: ";",
        43: ",", 44: "/", 45: "N", 46: "M", 47: "."
    ]

    private var window: NSWindow?
    private let uiState = SettingsUIState()
    private var keyEventMonitor: Any?
    private var permissionRefreshTimer: Timer?

    var isWindowKey: Bool {
        window?.isKeyWindow == true
    }

    var isEditingTextInPreferences: Bool {
        window?.firstResponder is NSTextView
    }

    var isScanningMacro: Bool {
        uiState.scanningKeyboardID != nil
    }

    /// True while scanning or within 600ms after a scan finishes on the HID thread,
    /// ensuring the corresponding CGEvent keyDown/keyUp/NX_SYSDEFINED (e.g. ScrLk/Pause brightness)
    /// is completely swallowed and never leaks to macOS.
    var shouldSwallowEventsForScan: Bool {
        if uiState.scanningKeyboardID != nil {
            return true
        }
        let last = uiState.lastScanCompletedUptimeNs
        guard last > 0 else { return false }
        let now = DispatchTime.now().uptimeNanoseconds
        return now >= last && (now - last) < 600_000_000
    }

    func completeMacroScanFromTapBackupIfStillScanning(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        uiState.completeScanFromTapBackupIfStillScanning(keyCode: keyCode, modifiers: modifiers)
    }

    func show(selectedTab: Int? = nil) {
        if let selectedTab {
            uiState.selectedTab = selectedTab
        }
        uiState.refreshLearnedCount()
        uiState.refreshRunningApps()
        KeyboardDeviceManager.shared.refreshPermissionAndDevices()
        MacroExecutionManager.shared.refreshPermissionAndTap()
        if let window {
            installKeyMonitorIfNeeded()
            startPermissionRefreshTimerIfNeeded()
            present(window)
            return
        }

        let rootView = SettingsRootView(
            settings: VolleySettings.shared,
            uiState: uiState,
            lexiconManager: DomainLexiconManager.shared,
            englishLexiconManager: EnglishLexiconManager.shared,
            downloader: LLMModelDownloader.shared,
            serverManager: LocalLLMServerManager.shared,
            keyboardManager: KeyboardDeviceManager.shared,
            macroManager: MacroExecutionManager.shared,
            morseManager: MorseKeyerManager.shared
        )
        let hostingController = NSHostingController(rootView: rootView)

        let win = NSWindow(contentViewController: hostingController)
        win.title = "Volley 速录 偏好设置"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()

        self.window = win
        installKeyMonitorIfNeeded()
        startPermissionRefreshTimerIfNeeded()
        present(win)
    }

    private func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        uiState.refreshRunningApps()
        KeyboardDeviceManager.shared.refreshPermissionAndDevices()
        MacroExecutionManager.shared.refreshPermissionAndTap()
    }

    func windowDidResignKey(_ notification: Notification) {
        uiState.resetPressedKeys()
        uiState.stopMacroScan()
    }

    func windowWillClose(_ notification: Notification) {
        uiState.resetPressedKeys()
        uiState.stopMacroScan()
        stopPermissionRefreshTimer()
        removeKeyMonitor()
    }

    private func startPermissionRefreshTimerIfNeeded() {
        guard permissionRefreshTimer == nil else { return }
        permissionRefreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            guard self.uiState.selectedTab == 4 else { return }
            // Stop polling once both permissions are already granted (IOHIDManager handles hot-plug automatically)
            guard !KeyboardDeviceManager.shared.hasInputMonitoringPermission
                || !MacroExecutionManager.shared.hasAccessibilityPermission else {
                return
            }
            KeyboardDeviceManager.shared.refreshPermissionAndDevices()
            MacroExecutionManager.shared.refreshPermissionAndTap()
        }
    }

    private func stopPermissionRefreshTimer() {
        permissionRefreshTimer?.invalidate()
        permissionRefreshTimer = nil
    }

    private func installKeyMonitorIfNeeded() {
        guard keyEventMonitor == nil else { return }
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self,
                  let window = self.window,
                  window.isKeyWindow else {
                return event
            }

            // Macro key scanning in 键盘分配 tab (tag 4)
            if self.uiState.selectedTab == 4, self.uiState.scanningKeyboardID != nil {
                if event.type == .flagsChanged {
                    self.uiState.handleLocalMonitorFlagsChangedDuringScan(event)
                    return event
                }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                // Always allow Cmd+Q so the user is never blocked from quitting
                if mods == [.command] && event.keyCode == 12 {
                    return event
                }
                if event.type == .keyDown {
                    self.uiState.handleLocalMonitorKeyDownDuringScan(event)
                }
                return nil
            }

            guard self.uiState.selectedTab == 1, event.type != .flagsChanged else {
                return event
            }

            // Pass through shortcuts (Cmd+W, Cmd+Q, etc.)
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if !mods.intersection([.command, .control, .option]).isEmpty {
                return event
            }

            guard let keyLabel = Self.ansiKeyCodeToLabel[event.keyCode] else {
                return event
            }

            if event.type == .keyDown {
                self.uiState.handleTestKeyDown(keyCode: event.keyCode, qwertyLabel: keyLabel)
            } else if event.type == .keyUp {
                self.uiState.handleTestKeyUp(keyCode: event.keyCode, qwertyLabel: keyLabel)
            }
            // Swallow key event in layout test tab to avoid system alert beep
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let monitor = keyEventMonitor {
            NSEvent.removeMonitor(monitor)
            keyEventMonitor = nil
        }
    }
}
