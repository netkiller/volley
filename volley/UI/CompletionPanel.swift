//
//  CompletionPanel.swift
//  volley
//
//  Lightweight, non-activating floating suggestion pill for local AI sentence continuation.
//

import AppKit
import Combine
import SwiftUI

final class CompletionPanelViewModel: ObservableObject {
    @Published var suggestionText: String = ""
    @Published var acceptBadge: String = "Tab"

    var onAccept: (() -> Void)?
    var onDismiss: (() -> Void)?
}

private struct CompletionPillView: View {
    @ObservedObject var model: CompletionPanelViewModel

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.onAccept?()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)

                    Text(model.suggestionText)
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(model.acceptBadge)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(Color.primary.opacity(0.14), lineWidth: 0.5)
                        )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                model.onDismiss?()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .help("关闭建议 (Esc)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 6)
        .fixedSize()
    }
}

final class CompletionPanelController {
    static let shared = CompletionPanelController()

    private let panel: NSPanel
    private let hostingView: NSHostingView<CompletionPillView>
    private let effectView: NSVisualEffectView
    private let viewModel = CompletionPanelViewModel()

    private init() {
        let initialRect = NSRect(x: 0, y: 0, width: 180, height: 34)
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
        effectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.4).cgColor

        hostingView = NSHostingView(rootView: CompletionPillView(model: viewModel))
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

    func show(
        suggestion: String,
        acceptBadge: String,
        cursorRect: NSRect,
        onAccept: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        viewModel.suggestionText = suggestion
        viewModel.acceptBadge = acceptBadge
        viewModel.onAccept = onAccept
        viewModel.onDismiss = onDismiss

        hostingView.layoutSubtreeIfNeeded()
        let contentSize = hostingView.fittingSize
        let panelSize = NSSize(
            width: min(max(contentSize.width, 90), 460),
            height: max(contentSize.height, 30)
        )

        let origin = computeOrigin(for: panelSize, near: cursorRect)
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        if !panel.isVisible {
            panel.orderFront(nil)
        }
    }

    func hide() {
        viewModel.onAccept = nil
        viewModel.onDismiss = nil
        if panel.isVisible {
            panel.orderOut(nil)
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
