//
//  CandidatePanel.swift
//  volley
//
//  Native macOS-style single-row floating candidate bar (no pinyin header above)
//  with downward-expanding 5 × N matrix grid for additional words & characters,
//  plus brief mode indicator HUD.
//

import AppKit
import Combine
import SwiftUI

final class CandidateViewModel: ObservableObject {
    static let gridColumns: Int = 5

    @Published var allCandidates: [Candidate] = []
    @Published var pageCandidates: [Candidate] = []
    @Published var selectedIndex: Int = 0
    @Published var highlightedIndexInPage: Int = 0
    @Published var isExpanded: Bool = false

    var onSelectIndexInPage: ((Int) -> Void)?
    var onSelectAbsoluteIndex: ((Int) -> Void)?
    var onToggleExpanded: (() -> Void)?

    var hasMoreCandidates: Bool {
        allCandidates.count > pageCandidates.count && !pageCandidates.isEmpty
    }
}

private struct CandidateBarView: View {
    @ObservedObject var model: CandidateViewModel

    private let columns = CandidateViewModel.gridColumns

    var body: some View {
        Group {
            if model.isExpanded && !model.allCandidates.isEmpty {
                expandedMatrixView
            } else {
                compactSingleRowView
            }
        }
        .fixedSize()
    }

    // MARK: - Collapsed: Native Single-Row Bar (No Pinyin Header)

    private var compactSingleRowView: some View {
        HStack(spacing: 4) {
            ForEach(Array(model.pageCandidates.enumerated()), id: \.offset) { idx, candidate in
                let isSelected = (idx == model.highlightedIndexInPage)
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
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? Color.accentColor : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if model.hasMoreCandidates {
                Rectangle()
                    .fill(Color.secondary.opacity(0.22))
                    .frame(width: 0.75, height: 18)
                    .padding(.horizontal, 2)

                Button {
                    model.onToggleExpanded?()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("向下展开更多候选词 (↓)")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    // MARK: - Expanded: Downward 5 × N Matrix Grid

    private var expandedMatrixView: some View {
        let totalCount = model.allCandidates.count
        let rowCount = (totalCount + columns - 1) / columns
        let activeRow = min(max(0, model.selectedIndex / columns), max(0, rowCount - 1))
        let maxVisibleRows = min(rowCount, 6)
        let rowHeight: CGFloat = 34
        let listHeight = CGFloat(maxVisibleRows) * rowHeight + CGFloat(max(0, maxVisibleRows - 1)) * 3

        // Size columns cleanly based on longest visible candidate (keeps 5 columns crisp and aligned)
        let maxChars = model.allCandidates.prefix(30).map(\.text.count).max() ?? 2
        let cellWidth: CGFloat = {
            switch maxChars {
            case 0...1: return 54
            case 2: return 68
            case 3: return 82
            case 4: return 96
            default: return 112
            }
        }()
        let gridWidth = cellWidth * CGFloat(columns) + CGFloat(columns - 1) * 4

        return HStack(alignment: .top, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: rowCount > maxVisibleRows) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(0..<rowCount, id: \.self) { rowIdx in
                            let rowStart = rowIdx * columns
                            let rowEnd = min(rowStart + columns, totalCount)
                            let isActiveRow = (rowIdx == activeRow)

                            HStack(spacing: 4) {
                                ForEach(0..<columns, id: \.self) { colIdx in
                                    let absIdx = rowStart + colIdx
                                    if absIdx < rowEnd {
                                        let candidate = model.allCandidates[absIdx]
                                        let isSelected = (absIdx == model.selectedIndex)
                                        Button {
                                            model.onSelectAbsoluteIndex?(absIdx)
                                        } label: {
                                            HStack(alignment: .firstTextBaseline, spacing: 3) {
                                                if isActiveRow {
                                                    Text("\(colIdx + 1)")
                                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                                                }
                                                Text(candidate.text)
                                                    .font(.system(size: 15.5, weight: isSelected ? .medium : .regular))
                                                    .foregroundStyle(isSelected ? Color.white : .primary)
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                            }
                                            .frame(width: cellWidth, height: rowHeight - 4, alignment: .leading)
                                            .padding(.horizontal, 6)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(isSelected ? Color.accentColor : Color.clear)
                                            )
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    } else {
                                        Color.clear
                                            .frame(width: cellWidth + 12, height: rowHeight - 4)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isActiveRow ? Color.secondary.opacity(0.08) : Color.clear)
                            )
                            .id(rowIdx)
                        }
                    }
                    .padding(.vertical, 2)
                    .padding(.trailing, rowCount > maxVisibleRows ? 10 : 0)
                }
                .frame(
                    width: gridWidth + CGFloat(columns) * 12 + (rowCount > maxVisibleRows ? 12 : 0),
                    height: listHeight + 6
                )
                .onChange(of: activeRow) { _, targetRow in
                    proxy.scrollTo(targetRow, anchor: .center)
                }
            }

            Rectangle()
                .fill(Color.secondary.opacity(0.22))
                .frame(width: 0.75)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)

            VStack(spacing: 4) {
                Button {
                    model.onToggleExpanded?()
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("收起为单行候选栏")

                Spacer(minLength: 0)
            }
            .padding(.top, 5)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

final class CandidatePanelController {
    static let shared = CandidatePanelController()

    private let panel: NSPanel
    private let hostingView: NSHostingView<CandidateBarView>
    private let effectView: NSVisualEffectView
    private let viewModel = CandidateViewModel()

    private init() {
        let initialRect = NSRect(x: 0, y: 0, width: 220, height: 38)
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
        allCandidates: [Candidate],
        pageCandidates: [Candidate],
        selectedIndex: Int,
        highlightedIndexInPage: Int,
        isExpanded: Bool,
        cursorRect: NSRect,
        onSelectIndexInPage: @escaping (Int) -> Void,
        onSelectAbsoluteIndex: @escaping (Int) -> Void,
        onToggleExpanded: @escaping () -> Void
    ) {
        guard !pageCandidates.isEmpty else {
            hide()
            return
        }

        viewModel.allCandidates = allCandidates
        viewModel.pageCandidates = pageCandidates
        viewModel.selectedIndex = min(max(0, selectedIndex), max(0, allCandidates.count - 1))
        viewModel.highlightedIndexInPage = highlightedIndexInPage
        viewModel.isExpanded = isExpanded && allCandidates.count > pageCandidates.count
        viewModel.onSelectIndexInPage = onSelectIndexInPage
        viewModel.onSelectAbsoluteIndex = onSelectAbsoluteIndex
        viewModel.onToggleExpanded = onToggleExpanded

        hostingView.layoutSubtreeIfNeeded()
        let contentSize = hostingView.fittingSize
        let panelSize = NSSize(
            width: max(contentSize.width, 80),
            height: max(contentSize.height, 34)
        )

        let origin = computeOrigin(for: panelSize, near: cursorRect)
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        if !panel.isVisible {
            panel.orderFront(nil)
        }
    }

    func hide() {
        viewModel.isExpanded = false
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
