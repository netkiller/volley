//
//  EnglishPredictionPanel.swift
//  volley
//
//  Lightweight, non-activating floating bar displaying English word predictions
//  near the cursor when typing in English mode.
//

import AppKit
import Combine
import SwiftUI

final class EnglishPredictionViewModel: ObservableObject {
    @Published var typedPrefix: String = ""
    @Published var predictions: [EnglishPrediction] = []
    @Published var highlightedIndex: Int = 0

    var onSelectIndex: ((Int) -> Void)?
    var onDismiss: (() -> Void)?
}

private struct EnglishPredictionBarView: View {
    @ObservedObject var model: EnglishPredictionViewModel

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(model.predictions.enumerated()), id: \.offset) { idx, pred in
                let isHighlighted = (idx == model.highlightedIndex)
                Button {
                    model.onSelectIndex?(idx)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(idx + 1)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(isHighlighted ? Color.white.opacity(0.85) : .secondary)

                        HStack(spacing: 0) {
                            Text(model.typedPrefix)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(isHighlighted ? Color.white : .primary)
                            Text(pred.completionSuffix)
                                .font(.system(size: 13.5, weight: .regular))
                                .foregroundStyle(isHighlighted ? Color.white.opacity(0.92) : .secondary)
                        }

                        if isHighlighted {
                            Text("Tab")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.9))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                        .fill(Color.white.opacity(0.22))
                                )
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isHighlighted ? Color.accentColor : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Button {
                model.onDismiss?()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .help("关闭单词预测 (Esc)")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .fixedSize()
    }
}

final class EnglishPredictionPanelController {
    static let shared = EnglishPredictionPanelController()

    private let panel: NSPanel
    private let hostingView: NSHostingView<EnglishPredictionBarView>
    private let effectView: NSVisualEffectView
    private let viewModel = EnglishPredictionViewModel()
    private var outsideClickMonitor: Any?

    private init() {
        let initialRect = NSRect(x: 0, y: 0, width: 220, height: 34)
        panel = NSPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = false

        effectView = NSVisualEffectView(frame: initialRect)
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 9
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.38).cgColor

        hostingView = NSHostingView(rootView: EnglishPredictionBarView(model: viewModel))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: effectView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: effectView.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: effectView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: effectView.bottomAnchor)
        ])

        panel.contentView = effectView
    }

    var isVisible: Bool {
        panel.isVisible
    }

    func update(
        typedPrefix: String,
        predictions: [EnglishPrediction],
        highlightedIndex: Int,
        cursorRect: NSRect,
        onSelectIndex: @escaping (Int) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        guard !predictions.isEmpty else {
            hide()
            return
        }

        viewModel.typedPrefix = typedPrefix
        viewModel.predictions = predictions
        viewModel.highlightedIndex = min(max(highlightedIndex, 0), predictions.count - 1)
        viewModel.onSelectIndex = onSelectIndex
        viewModel.onDismiss = onDismiss

        hostingView.layoutSubtreeIfNeeded()
        let contentSize = hostingView.fittingSize
        let panelSize = NSSize(
            width: min(max(contentSize.width, 90), 680),
            height: max(contentSize.height, 30)
        )

        let origin = computeOrigin(for: panelSize, near: cursorRect)
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        if !panel.isVisible {
            panel.orderFront(nil)
        }
        installOutsideClickMonitorIfNeeded()
    }

    func hide() {
        removeOutsideClickMonitor()
        viewModel.onSelectIndex = nil
        viewModel.onDismiss = nil
        if panel.isVisible {
            panel.orderOut(nil)
        }
    }

    private func installOutsideClickMonitorIfNeeded() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            if !self.panel.frame.contains(NSEvent.mouseLocation) {
                DispatchQueue.main.async { [weak self] in
                    self?.viewModel.onDismiss?()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func computeOrigin(for size: NSSize, near cursorRect: NSRect) -> NSPoint {
        let anchorRect: NSRect
        if cursorRect.origin == .zero && cursorRect.size == .zero {
            let mouse = NSEvent.mouseLocation
            anchorRect = NSRect(x: mouse.x, y: mouse.y, width: 1, height: 18)
        } else {
            anchorRect = cursorRect
        }

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(anchorRect.origin) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let gap: CGFloat = 6
        var x = anchorRect.minX
        var y = anchorRect.minY - size.height - gap

        if y < visibleFrame.minY + 4 {
            y = anchorRect.maxY + gap
        }
        if y + size.height > visibleFrame.maxY - 4 {
            y = visibleFrame.maxY - size.height - 4
        }
        if x + size.width > visibleFrame.maxX - 8 {
            x = visibleFrame.maxX - size.width - 8
        }
        if x < visibleFrame.minX + 8 {
            x = visibleFrame.minX + 8
        }

        return NSPoint(x: round(x), y: round(y))
    }
}
