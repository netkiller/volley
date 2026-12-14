//
//  CandidatePanel.swift
//  volley
//
//  Native floating candidate bar and brief mode indicator HUD.
//

import AppKit
import Combine
import SwiftUI

final class CandidateViewModel: ObservableObject {
    @Published var preedit: String = ""
    @Published var pageCandidates: [Candidate] = []
    @Published var highlightedIndexInPage: Int = 0
    @Published var currentPage: Int = 0
    @Published var totalPages: Int = 1

    var onSelectIndexInPage: ((Int) -> Void)?
    var onPreviousPage: (() -> Void)?
    var onNextPage: (() -> Void)?
}

private struct CandidateBarView: View {
    @ObservedObject var model: CandidateViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Top row: segmented pinyin preedit
            HStack(spacing: 8) {
                Text(model.preedit)
                    .font(.system(size: 13, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if model.totalPages > 1 {
                    HStack(spacing: 4) {
                        Button {
                            model.onPreviousPage?()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.currentPage <= 0)
                        .opacity(model.currentPage <= 0 ? 0.35 : 0.8)

                        Text("\(model.currentPage + 1)/\(model.totalPages)")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(.tertiary)

                        Button {
                            model.onNextPage?()
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .disabled(model.currentPage + 1 >= model.totalPages)
                        .opacity(model.currentPage + 1 >= model.totalPages ? 0.35 : 0.8)
                    }
                }
            }

            // Bottom row: numbered horizontal candidates
            if !model.pageCandidates.isEmpty {
                HStack(spacing: 4) {
                    ForEach(Array(model.pageCandidates.enumerated()), id: \.offset) { idx, candidate in
                        let isSelected = idx == model.highlightedIndexInPage
                        Button {
                            model.onSelectIndexInPage?(idx)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                                Text(candidate.text)
                                    .font(.system(size: 16, weight: isSelected ? .medium : .regular))
                                    .foregroundStyle(isSelected ? Color.white : .primary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? Color.accentColor : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .fixedSize()
    }
}

final class CandidatePanelController {
    static let shared = CandidatePanelController()

    private let panel: NSPanel
    private let hostingView: NSHostingView<CandidateBarView>
    private let effectView: NSVisualEffectView
    private let viewModel = CandidateViewModel()

    private init() {
        let initialRect = NSRect(x: 0, y: 0, width: 220, height: 60)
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
        effectView.layer?.cornerRadius = 10
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0.5
        effectView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        hostingView = NSHostingView(rootView: CandidateBarView(model: viewModel))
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

    func update(
        preedit: String,
        pageCandidates: [Candidate],
        highlightedIndexInPage: Int,
        currentPage: Int,
        totalPages: Int,
        cursorRect: NSRect,
        onSelectIndexInPage: @escaping (Int) -> Void,
        onPreviousPage: @escaping () -> Void,
        onNextPage: @escaping () -> Void
    ) {
        viewModel.preedit = preedit
        viewModel.pageCandidates = pageCandidates
        viewModel.highlightedIndexInPage = highlightedIndexInPage
        viewModel.currentPage = currentPage
        viewModel.totalPages = max(totalPages, 1)
        viewModel.onSelectIndexInPage = onSelectIndexInPage
        viewModel.onPreviousPage = onPreviousPage
        viewModel.onNextPage = onNextPage

        hostingView.layoutSubtreeIfNeeded()
        let contentSize = hostingView.fittingSize
        let panelSize = NSSize(
            width: max(contentSize.width, 100),
            height: max(contentSize.height, 36)
        )

        let origin = computeOrigin(for: panelSize, near: cursorRect)
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        if !panel.isVisible {
            panel.orderFront(nil)
        }
    }

    func hide() {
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

        // Flip above caret if below screen bottom
        if y < visibleFrame.minY + 4 {
            y = anchorRect.maxY + gap
        }
        // Clamp vertically inside visible frame
        if y + size.height > visibleFrame.maxY - 4 {
            y = visibleFrame.maxY - size.height - 4
        }
        // Clamp horizontally inside visible frame
        if x + size.width > visibleFrame.maxX - 8 {
            x = visibleFrame.maxX - size.width - 8
        }
        if x < visibleFrame.minX + 8 {
            x = visibleFrame.minX + 8
        }

        return NSPoint(x: round(x), y: round(y))
    }
}

/// Lightweight floating HUD shown briefly when toggling Chinese / English mode via Shift.
final class ModeIndicatorHUD {
    static let shared = ModeIndicatorHUD()

    private let panel: NSPanel
    private let label: NSTextField
    private var hideWorkItem: DispatchWorkItem?

    private init() {
        let rect = NSRect(x: 0, y: 0, width: 44, height: 34)
        panel = NSPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let effectView = NSVisualEffectView(frame: rect)
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 8
        effectView.layer?.masksToBounds = true

        label = NSTextField(labelWithString: "中")
        label.font = .systemFont(ofSize: 16, weight: .semibold)
        label.textColor = .labelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        effectView.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: effectView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: effectView.centerYAnchor)
        ])

        panel.contentView = effectView
    }

    func show(modeText: String, near cursorRect: NSRect) {
        hideWorkItem?.cancel()
        label.stringValue = modeText

        let anchor: NSPoint
        if cursorRect.origin == .zero && cursorRect.size == .zero {
            anchor = NSEvent.mouseLocation
        } else {
            anchor = NSPoint(x: cursorRect.minX, y: cursorRect.minY - 40)
        }
        panel.setFrameOrigin(anchor)
        panel.alphaValue = 1.0
        panel.orderFront(nil)

        let work = DispatchWorkItem { [weak self] in
            self?.panel.orderOut(nil)
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }
}
