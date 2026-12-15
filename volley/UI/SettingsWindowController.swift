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

private enum ChordTestResult: Equatable {
    case idle
    case supported
    case notSupported
}

private final class SettingsUIState: ObservableObject {
    @Published var selectedTab: Int = 0
    @Published var learnedCount: Int = 0
    @Published var showResetConfirm: Bool = false
    @Published var copiedToast: String? = nil

    // Live keyboard chord / NKRO test state (used in 双拼布局 & 拼音布局 tabs)
    @Published var pressedKeyCodes: Set<UInt16> = []
    @Published var pressedKeys: Set<String> = []
    @Published var chordTestResult: ChordTestResult = .idle

    private var maxSimultaneousInBurst: Int = 0

    func refreshLearnedCount() {
        learnedCount = VolleyEngineProvider.shared.userDatabase?.totalEntryCount() ?? 0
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
        if pressedKeyCodes.isEmpty {
            if maxSimultaneousInBurst == 1 {
                chordTestResult = .notSupported
            }
            maxSimultaneousInBurst = 0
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

            aboutTab
                .tabItem {
                    Label("关于", systemImage: "info.circle")
                }
                .tag(2)
        }
        .padding(16)
        .frame(width: 570, height: 655)
        .onAppear {
            uiState.refreshLearnedCount()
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
                Section("并击输入（速录模式）") {
                    Toggle("启用声韵并击（同时按下声母与韵母，一击成音）", isOn: $settings.enableChordInput)
                        .disabled(settings.inputMode == .quanpin)
                    Toggle("并击容错重排（韵母先按下时自动纠正声韵顺序）", isOn: $settings.enableChordAutoReorder)
                        .disabled(settings.inputMode == .quanpin || !settings.enableChordInput)
                    Picker("并击判定窗口", selection: $settings.chordWindowMs) {
                        Text("40 ms（极速）").tag(40)
                        Text("55 ms（推荐）").tag(55)
                        Text("75 ms（宽松）").tag(75)
                        Text("100 ms（超宽）").tag(100)
                    }
                    .disabled(settings.inputMode == .quanpin || !settings.enableChordInput)
                }

            Section("词频调整记忆") {
                Toggle("启用词频调整记忆（优先推荐常用及最近选择的词）", isOn: $settings.enableUserLearning)
                Toggle("自动记忆连续选词组成的新词", isOn: $settings.enableAutoLearnPhrase)
                    .disabled(!settings.enableUserLearning)

                HStack {
                    Text("已记忆词条数：\(uiState.learnedCount) 条")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("刷新") {
                        uiState.refreshLearnedCount()
                    }
                    Button("清空记忆", role: .destructive) {
                        uiState.showResetConfirm = true
                    }
                    .disabled(uiState.learnedCount == 0)
                }
            }

            Section("中英切换（大小写键）") {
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

                Toggle("同时允许单击 Shift 切换中/英", isOn: $settings.enableShiftToggle)

                Text("提示：若已在「系统设置 → 键盘」开启“使用中/英键切换「ABC」输入法”，短按 ⇪ 会由系统直接切换至 ABC，长按 ⇪ 则触发上方设置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                uiState.refreshLearnedCount()
            }
        } message: {
            Text("此操作会删除已学习的词频偏好和自造词，系统内置词库不受影响。")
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

            // Preserved NKRO / simultaneous chord detection banner
            chordStatusBanner
                .frame(maxWidth: .infinity)

            Text("请同时按下两个字母键检查你的键盘是否支持并击")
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
                Text("它的设计灵感源自专业“速录机”。速录机之所以能够实现极速录入，核心在于其并击原理：同时按下多个按键，让声母与韵母同步触发，一次并击即可完成一个汉字的输入。过去受限于传统薄膜键盘的硬件特性，无法同时识别多键信号，普通键盘难以实现并击；而如今全键无冲机械键盘的普及，让系统能够精准捕捉同时按下的一组按键，使在日常键盘上实现速录并击成为可能。")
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

    func show() {
        uiState.refreshLearnedCount()
        if let window {
            installKeyMonitorIfNeeded()
            present(window)
            return
        }

        let rootView = SettingsRootView(settings: VolleySettings.shared, uiState: uiState)
        let hostingController = NSHostingController(rootView: rootView)

        let win = NSWindow(contentViewController: hostingController)
        win.title = "Volley 速录 偏好设置"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()

        self.window = win
        installKeyMonitorIfNeeded()
        present(win)
    }

    private func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowDidResignKey(_ notification: Notification) {
        uiState.resetPressedKeys()
    }

    func windowWillClose(_ notification: Notification) {
        uiState.resetPressedKeys()
        removeKeyMonitor()
    }

    private func installKeyMonitorIfNeeded() {
        guard keyEventMonitor == nil else { return }
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self,
                  let window = self.window,
                  window.isKeyWindow,
                  self.uiState.selectedTab == 1 else {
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
