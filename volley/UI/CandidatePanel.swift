//
//  CandidatePanel.swift
//  volley
//
//  Native macOS-style single-row floating candidate bar (no pinyin header above)
//  with downward-expanding 5 × N matrix grid (5 visible rows × pageSize columns;
//  active row shows 1..N numbers and responds to both keyboard & mouse hover),
//  plus right-side Unicode emoji/symbol/flag category rail and mode indicator HUD.
//

import AppKit
import Combine
import SwiftUI

final class CandidateViewModel: ObservableObject {
    static let expandedVisibleRows: Int = 5

    @Published var allCandidates: [Candidate] = []
    @Published var pageCandidates: [Candidate] = []
    @Published var columnsPerRow: Int = 5
    @Published var selectedIndex: Int = 0
    @Published var highlightedIndexInPage: Int = 0
    @Published var isExpanded: Bool = false
    @Published var activeTab: CandidatePanelTab = .candidates
    @Published var unicodeSymbols: [String] = []
    @Published var selectedSymbolIndex: Int = 0
    @Published var scrollRequestSerial: UInt64 = 0

    var onSelectIndexInPage: ((Int) -> Void)?
    var onSelectAbsoluteIndex: ((Int) -> Void)?
    var onHoverIndex: ((Int) -> Void)?
    var onSelectTab: ((CandidatePanelTab) -> Void)?
    var onSelectUnicodeSymbol: ((String) -> Void)?
    var onToggleExpanded: (() -> Void)?
}

private struct CandidateBarView: View {
    @ObservedObject var model: CandidateViewModel

    var body: some View {
        Group {
            if model.isExpanded {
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
            .help("向下展开 5×n 候选词、表情符号与 Unicode 字符 (↓)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    // MARK: - Expanded: Downward 5 × N Matrix Grid + Right Category Rail (Emoji / Symbols / Flags / Unicode)

    private var expandedMatrixView: some View {
        let columns = max(1, model.columnsPerRow)
        let visibleRows = CandidateViewModel.expandedVisibleRows
        let rowHeight: CGFloat = 32
        let rowSpacing: CGFloat = 3
        let colSpacing: CGFloat = 4
        let listHeight = CGFloat(visibleRows) * rowHeight + CGFloat(max(0, visibleRows - 1)) * rowSpacing + 4

        let isUnicodeTab: Bool
        let isEmojiStyle: Bool
        let totalCount: Int
        let currentIndex: Int
        switch model.activeTab {
        case .candidates:
            isUnicodeTab = false
            isEmojiStyle = false
            totalCount = model.allCandidates.count
            currentIndex = model.selectedIndex
        case .unicode(let category):
            isUnicodeTab = true
            isEmojiStyle = category.isEmojiStyle
            totalCount = model.unicodeSymbols.count
            currentIndex = model.selectedSymbolIndex
        }

        let rowCount = max(1, (totalCount + columns - 1) / columns)
        let activeRow = min(max(0, currentIndex / columns), max(0, rowCount - 1))

        // Keep cell width anchored to the current candidates (with room for 1..N digit on active row)
        // so switching tabs or moving hover across rows never shifts the panel under the pointer.
        let sampleCount = columns * visibleRows
        let maxChars = model.allCandidates.prefix(sampleCount).map(\.text.count).max() ?? 2
        let cellWidth: CGFloat = {
            switch maxChars {
            case 0...1: return 48
            case 2: return 64
            case 3: return 78
            case 4: return 92
            default: return 106
            }
        }()
        let cellOuterWidth = cellWidth + 10
        let gridWidth = cellOuterWidth * CGFloat(columns) + CGFloat(columns - 1) * colSpacing

        return HStack(alignment: .top, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: rowCount > visibleRows) {
                    LazyVStack(alignment: .leading, spacing: rowSpacing) {
                        ForEach(0..<rowCount, id: \.self) { rowIdx in
                            let rowStart = rowIdx * columns
                            let rowEnd = min(rowStart + columns, totalCount)
                            let isActiveRow = (rowIdx == activeRow)

                            HStack(spacing: colSpacing) {
                                ForEach(0..<columns, id: \.self) { colIdx in
                                    let absIdx = rowStart + colIdx
                                    if absIdx < rowEnd {
                                        if isUnicodeTab {
                                            let symbol = model.unicodeSymbols[absIdx]
                                            let isSelected = (absIdx == model.selectedSymbolIndex)
                                            Button {
                                                model.onSelectUnicodeSymbol?(symbol)
                                            } label: {
                                                HStack(alignment: .center, spacing: 3) {
                                                    Text(isActiveRow ? "\(colIdx + 1)" : "")
                                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                                                        .frame(width: 11, alignment: .trailing)
                                                    Text(symbol)
                                                        .font(.system(size: isEmojiStyle ? 19 : 16, weight: .regular))
                                                        .foregroundStyle(isSelected ? Color.white : .primary)
                                                        .lineLimit(1)
                                                        .minimumScaleFactor(0.7)
                                                        .frame(maxWidth: .infinity, alignment: .center)
                                                }
                                                .frame(width: cellWidth, height: rowHeight - 2, alignment: .leading)
                                                .padding(.horizontal, 5)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .fill(isSelected ? Color.accentColor : Color.clear)
                                                )
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .onHover { hovering in
                                                if hovering {
                                                    model.onHoverIndex?(absIdx)
                                                }
                                            }
                                        } else {
                                            let candidate = model.allCandidates[absIdx]
                                            let isSelected = (absIdx == model.selectedIndex)
                                            Button {
                                                model.onSelectAbsoluteIndex?(absIdx)
                                            } label: {
                                                HStack(alignment: .firstTextBaseline, spacing: 3) {
                                                    Text(isActiveRow ? "\(colIdx + 1)" : "")
                                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                                                        .frame(width: 11, alignment: .trailing)
                                                    Text(candidate.text)
                                                        .font(.system(size: 15.5, weight: isSelected ? .medium : .regular))
                                                        .foregroundStyle(isSelected ? Color.white : .primary)
                                                        .lineLimit(1)
                                                        .truncationMode(.tail)
                                                    Spacer(minLength: 0)
                                                }
                                                .frame(width: cellWidth, height: rowHeight - 2, alignment: .leading)
                                                .padding(.horizontal, 5)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .fill(isSelected ? Color.accentColor : Color.clear)
                                                )
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .onHover { hovering in
                                                if hovering {
                                                    model.onHoverIndex?(absIdx)
                                                }
                                            }
                                        }
                                    } else {
                                        Color.clear
                                            .frame(width: cellOuterWidth, height: rowHeight - 2)
                                            .contentShape(Rectangle())
                                            .onHover { hovering in
                                                if hovering && rowStart < rowEnd {
                                                    model.onHoverIndex?(rowEnd - 1)
                                                }
                                            }
                                    }
                                }
                            }
                            .frame(height: rowHeight)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isActiveRow ? Color.secondary.opacity(0.08) : Color.clear)
                            )
                            .id(rowIdx)
                        }
                    }
                    .padding(.vertical, 2)
                    .padding(.trailing, 10)
                }
                .frame(
                    width: gridWidth + 12,
                    height: listHeight
                )
                .onAppear {
                    if activeRow > 0 {
                        proxy.scrollTo(activeRow, anchor: .center)
                    }
                }
                .onChange(of: model.scrollRequestSerial) { _, _ in
                    proxy.scrollTo(activeRow, anchor: .center)
                }
                .onChange(of: model.activeTab) { _, _ in
                    proxy.scrollTo(0, anchor: .top)
                }
            }

            Rectangle()
                .fill(Color.secondary.opacity(0.22))
                .frame(width: 0.75, height: listHeight - 4)
                .padding(.vertical, 2)
                .padding(.horizontal, 4)

            rightCategoryRail(totalHeight: listHeight)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func rightCategoryRail(totalHeight: CGFloat) -> some View {
        let railWidth: CGFloat = 62
        return VStack(spacing: 4) {
            Button {
                model.onToggleExpanded?()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: railWidth, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("收起为单行候选栏")

            Rectangle()
                .fill(Color.secondary.opacity(0.18))
                .frame(width: railWidth - 8, height: 0.75)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    categoryTabButton(
                        tab: .candidates,
                        icon: "词",
                        title: "候选",
                        tooltip: "返回候选词/字 (5×n)",
                        isEmojiIcon: false,
                        width: railWidth
                    )
                    ForEach(UnicodeSymbolCategoryID.allCases) { category in
                        categoryTabButton(
                            tab: .unicode(category),
                            icon: category.iconText,
                            title: category.shortTitle,
                            tooltip: category.tooltip,
                            isEmojiIcon: category.isEmojiStyle,
                            width: railWidth
                        )
                    }
                }
                .padding(.vertical, 1)
            }
            .frame(width: railWidth, height: max(40, totalHeight - 31))
        }
        .frame(width: railWidth, height: totalHeight, alignment: .top)
    }

    private func categoryTabButton(
        tab: CandidatePanelTab,
        icon: String,
        title: String,
        tooltip: String,
        isEmojiIcon: Bool,
        width: CGFloat
    ) -> some View {
        let isActive = (model.activeTab == tab)
        return Button {
            model.onSelectTab?(tab)
        } label: {
            HStack(spacing: 4) {
                Text(icon)
                    .font(.system(size: isEmojiIcon ? 12 : 11, weight: .medium))
                    .frame(width: 18, alignment: .center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(title)
                    .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? Color.white : .primary)
            .frame(width: width - 2, height: 22, alignment: .leading)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isActive ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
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
        panel.acceptsMouseMovedEvents = true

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
        pageSize: Int,
        selectedIndex: Int,
        highlightedIndexInPage: Int,
        isExpanded: Bool,
        activeTab: CandidatePanelTab,
        unicodeSymbols: [String],
        selectedSymbolIndex: Int,
        cursorRect: NSRect,
        onSelectIndexInPage: @escaping (Int) -> Void,
        onSelectAbsoluteIndex: @escaping (Int) -> Void,
        onHoverIndex: @escaping (Int) -> Void,
        onSelectTab: @escaping (CandidatePanelTab) -> Void,
        onSelectUnicodeSymbol: @escaping (String) -> Void,
        onToggleExpanded: @escaping () -> Void
    ) {
        guard !pageCandidates.isEmpty || (isExpanded && activeTab != .candidates && !unicodeSymbols.isEmpty) else {
            hide()
            return
        }

        let cols = max(1, pageSize)
        viewModel.allCandidates = allCandidates
        viewModel.pageCandidates = pageCandidates
        viewModel.columnsPerRow = cols
        viewModel.selectedIndex = min(max(0, selectedIndex), max(0, allCandidates.count - 1))
        viewModel.highlightedIndexInPage = highlightedIndexInPage
        viewModel.isExpanded = isExpanded
        viewModel.activeTab = isExpanded ? activeTab : .candidates
        viewModel.unicodeSymbols = unicodeSymbols
        viewModel.selectedSymbolIndex = min(max(0, selectedSymbolIndex), max(0, unicodeSymbols.count - 1))
        viewModel.scrollRequestSerial &+= 1
        viewModel.onSelectIndexInPage = onSelectIndexInPage
        viewModel.onSelectAbsoluteIndex = onSelectAbsoluteIndex
        viewModel.onHoverIndex = onHoverIndex
        viewModel.onSelectTab = onSelectTab
        viewModel.onSelectUnicodeSymbol = onSelectUnicodeSymbol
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

    func updateHoveredSelection(index: Int, isUnicode: Bool) {
        if isUnicode {
            let clamped = min(max(0, index), max(0, viewModel.unicodeSymbols.count - 1))
            if viewModel.selectedSymbolIndex != clamped {
                viewModel.selectedSymbolIndex = clamped
            }
        } else {
            let clamped = min(max(0, index), max(0, viewModel.allCandidates.count - 1))
            if viewModel.selectedIndex != clamped {
                viewModel.selectedIndex = clamped
            }
        }
    }

    func hide() {
        viewModel.isExpanded = false
        viewModel.activeTab = .candidates
        viewModel.selectedSymbolIndex = 0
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
