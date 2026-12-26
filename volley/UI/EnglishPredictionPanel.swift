//
//  EnglishPredictionPanel.swift
//  volley
//
//  Lightweight, non-activating floating bar displaying English word predictions
//  near the cursor when typing in English mode, with a downward-expanding 5 × N
//  matrix grid (N = pageSize from Preferences, e.g. 5 × 9) + developer lexicon
//  category rail (SQL, Linux, DevOps, Java, Python, Rust, Go, Swift, JS/TS, C/C++).
//

import AppKit
import Combine
import SwiftUI

enum EnglishPredictionPanelTab: Equatable, Hashable {
    case predictions
    case pack(id: String)
}

final class EnglishPredictionViewModel: ObservableObject {
    static let expandedVisibleRows: Int = 5

    @Published var typedPrefix: String = ""
    @Published var predictions: [EnglishPrediction] = []
    @Published var packTerms: [String] = []
    @Published var packTabs: [EnglishLexiconTabInfo] = []
    @Published var columnsPerRow: Int = 5
    @Published var highlightedIndex: Int = 0
    @Published var isExpanded: Bool = false
    @Published var activeTab: EnglishPredictionPanelTab = .predictions
    @Published var showTabAcceptBadge: Bool = true
    @Published var maxPanelWidth: CGFloat = 1360
    @Published var scrollRequestSerial: UInt64 = 0

    var onSelectPredictionIndex: ((Int) -> Void)?
    var onSelectPackTerm: ((String) -> Void)?
    var onHoverIndex: ((Int) -> Void)?
    var onSelectTab: ((EnglishPredictionPanelTab) -> Void)?
    var onToggleExpanded: (() -> Void)?
    var onDismiss: (() -> Void)?
}

private struct EnglishPredictionBarView: View {
    private static let compactMeasureFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)

    @ObservedObject var model: EnglishPredictionViewModel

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

    private func measuredCompactWidth(for word: String, maxWidth: CGFloat) -> CGFloat {
        let raw = (word as NSString).size(withAttributes: [.font: Self.compactMeasureFont]).width
        return max(18, min(ceil(raw) + 3, maxWidth))
    }

    private func attributedPrediction(
        prefix: String,
        suffix: String,
        isHighlighted: Bool,
        fontSize: CGFloat
    ) -> AttributedString {
        var result = AttributedString(prefix)
        result.font = .system(size: fontSize, weight: .semibold)
        result.foregroundColor = isHighlighted ? .white : .primary

        var suffixAttr = AttributedString(suffix)
        suffixAttr.font = .system(size: fontSize, weight: .regular)
        suffixAttr.foregroundColor = isHighlighted ? Color.white.opacity(0.92) : .secondary

        result.append(suffixAttr)
        return result
    }

    // MARK: - Collapsed: Single-Row English Prediction Bar + Expand Button

    private var compactSingleRowView: some View {
        let maxCols = max(1, model.columnsPerRow)
        let visiblePredictions = Array(model.predictions.prefix(maxCols))
        let count = max(1, visiblePredictions.count)
        let perItemOverhead: CGFloat = 34 // index digit + horizontal padding + spacing
        let tabBadgeOverhead: CGFloat = model.showTabAcceptBadge ? 38 : 0
        let fixedChrome: CGFloat = 56 + tabBadgeOverhead
        let availableTextBudget = max(240, model.maxPanelWidth - fixedChrome - CGFloat(count) * perItemOverhead)
        let maxWordWidth = max(56, min(160, floor(availableTextBudget / CGFloat(count))))

        return HStack(spacing: 4) {
            ForEach(Array(visiblePredictions.enumerated()), id: \.offset) { idx, pred in
                let isHighlighted = (idx == model.highlightedIndex)
                let wordWidth = measuredCompactWidth(for: pred.word, maxWidth: maxWordWidth)
                Button {
                    model.onSelectPredictionIndex?(idx)
                } label: {
                    HStack(alignment: .center, spacing: 5) {
                        Text("\(idx + 1)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(isHighlighted ? Color.white.opacity(0.85) : .secondary)
                            .lineLimit(1)
                            .fixedSize()

                        Text(
                            attributedPrediction(
                                prefix: model.typedPrefix,
                                suffix: pred.completionSuffix,
                                isHighlighted: isHighlighted,
                                fontSize: 13.5
                            )
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: wordWidth, alignment: .leading)
                        .clipped()

                        if isHighlighted && model.showTabAcceptBadge {
                            Text("Tab")
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.9))
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                        .fill(Color.white.opacity(0.22))
                                )
                        }
                    }
                    .frame(height: 24)
                    .padding(.horizontal, 7)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isHighlighted ? Color.accentColor : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(pred.word)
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
            .help("向下展开更多预测与开发词库 (SQL / Linux / Java / Python...) (↓)")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
    }

    // MARK: - Expanded: 5 × N Matrix Grid (N = pageSize) + Developer Lexicon Category Rail

    private var expandedMatrixView: some View {
        let columns = max(1, model.columnsPerRow)
        let visibleRows = EnglishPredictionViewModel.expandedVisibleRows
        let rowHeight: CGFloat = 32
        let rowSpacing: CGFloat = 3
        let colSpacing: CGFloat = columns >= 8 ? 3 : 4
        let listHeight = CGFloat(visibleRows) * rowHeight + CGFloat(max(0, visibleRows - 1)) * rowSpacing + 4

        let isPackTab: Bool
        let totalCount: Int
        switch model.activeTab {
        case .predictions:
            isPackTab = false
            totalCount = model.predictions.count
        case .pack:
            isPackTab = true
            totalCount = model.packTerms.count
        }

        let rowCount = max(1, (totalCount + columns - 1) / columns)
        let activeRow = min(max(0, model.highlightedIndex / columns), max(0, rowCount - 1))

        let preferredCellWidth: CGFloat = {
            switch columns {
            case ...5: return 148
            case 6: return 134
            case 7: return 122
            case 8: return 112
            default: return 106
            }
        }()
        let cellHorizontalPad: CGFloat = columns >= 8 ? 4 : 5
        let railAndChromeWidth: CGFloat = 128
        let maxGridBudget = max(320, model.maxPanelWidth - railAndChromeWidth)
        let maxCellOuter = floor((maxGridBudget - CGFloat(columns - 1) * colSpacing) / CGFloat(columns))
        let cellWidth = max(64, min(preferredCellWidth, maxCellOuter - cellHorizontalPad * 2))
        let cellOuterWidth = cellWidth + cellHorizontalPad * 2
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
                                        let isSelected = (absIdx == model.highlightedIndex)
                                        if isPackTab {
                                            let term = model.packTerms[absIdx]
                                            Button {
                                                model.onSelectPackTerm?(term)
                                            } label: {
                                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                                    Text(isActiveRow ? "\(colIdx + 1)" : "")
                                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                                                        .frame(width: 11, alignment: .trailing)
                                                    Text(term)
                                                        .font(.system(size: 13, weight: isSelected ? .medium : .regular, design: .monospaced))
                                                        .foregroundStyle(isSelected ? Color.white : .primary)
                                                        .lineLimit(1)
                                                        .truncationMode(.tail)
                                                    Spacer(minLength: 0)
                                                }
                                                .frame(width: cellWidth, height: rowHeight - 2, alignment: .leading)
                                                .padding(.horizontal, cellHorizontalPad)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .fill(isSelected ? Color.accentColor : Color.clear)
                                                )
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .help(term)
                                            .onHover { hovering in
                                                if hovering {
                                                    model.onHoverIndex?(absIdx)
                                                }
                                            }
                                        } else {
                                            let pred = model.predictions[absIdx]
                                            Button {
                                                model.onSelectPredictionIndex?(absIdx)
                                            } label: {
                                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                                    Text(isActiveRow ? "\(colIdx + 1)" : "")
                                                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                                        .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
                                                        .frame(width: 11, alignment: .trailing)
                                                    Text(
                                                        attributedPrediction(
                                                            prefix: model.typedPrefix,
                                                            suffix: pred.completionSuffix,
                                                            isHighlighted: isSelected,
                                                            fontSize: 13
                                                        )
                                                    )
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                                    Spacer(minLength: 0)
                                                }
                                                .frame(width: cellWidth, height: rowHeight - 2, alignment: .leading)
                                                .padding(.horizontal, cellHorizontalPad)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                        .fill(isSelected ? Color.accentColor : Color.clear)
                                                )
                                                .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .help(pred.word)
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
        let railWidth: CGFloat = 78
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
            .help("收起为单行预测栏")

            Rectangle()
                .fill(Color.secondary.opacity(0.18))
                .frame(width: railWidth - 8, height: 0.75)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 2) {
                    railTabButton(
                        tab: .predictions,
                        systemImage: "textformat.abc",
                        title: "预测",
                        tooltip: "返回英文单词预测",
                        width: railWidth
                    )
                    ForEach(model.packTabs) { packTab in
                        railTabButton(
                            tab: .pack(id: packTab.id),
                            systemImage: packTab.icon,
                            title: packTab.shortTitle,
                            tooltip: packTab.fullName,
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

    private func railTabButton(
        tab: EnglishPredictionPanelTab,
        systemImage: String,
        title: String,
        tooltip: String,
        width: CGFloat
    ) -> some View {
        let isActive = (model.activeTab == tab)
        return Button {
            model.onSelectTab?(tab)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .medium))
                    .frame(width: 15, alignment: .center)
                Text(title)
                    .font(.system(size: 11.5, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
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
        panel.acceptsMouseMovedEvents = true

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
        packTerms: [String],
        packTabs: [EnglishLexiconTabInfo],
        pageSize: Int,
        highlightedIndex: Int,
        isExpanded: Bool,
        activeTab: EnglishPredictionPanelTab,
        showTabAcceptBadge: Bool = true,
        cursorRect: NSRect,
        onSelectPredictionIndex: @escaping (Int) -> Void,
        onSelectPackTerm: @escaping (String) -> Void,
        onHoverIndex: @escaping (Int) -> Void,
        onSelectTab: @escaping (EnglishPredictionPanelTab) -> Void,
        onToggleExpanded: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        let activeCount: Int = {
            if isExpanded, case .pack = activeTab {
                return packTerms.count
            }
            return predictions.count
        }()
        guard activeCount > 0 || (isExpanded && !packTabs.isEmpty) else {
            hide()
            return
        }

        let cols = max(1, pageSize)
        let screenWidth = targetVisibleFrame(near: cursorRect).width
        let maxWidth = max(480, screenWidth - 16)

        viewModel.typedPrefix = typedPrefix
        viewModel.predictions = predictions
        viewModel.packTerms = packTerms
        viewModel.packTabs = packTabs
        viewModel.columnsPerRow = cols
        viewModel.isExpanded = isExpanded
        viewModel.activeTab = isExpanded ? activeTab : .predictions
        viewModel.showTabAcceptBadge = showTabAcceptBadge
        viewModel.maxPanelWidth = maxWidth
        viewModel.highlightedIndex = min(max(highlightedIndex, 0), max(0, activeCount - 1))
        viewModel.scrollRequestSerial &+= 1
        viewModel.onSelectPredictionIndex = onSelectPredictionIndex
        viewModel.onSelectPackTerm = onSelectPackTerm
        viewModel.onHoverIndex = onHoverIndex
        viewModel.onSelectTab = onSelectTab
        viewModel.onToggleExpanded = onToggleExpanded
        viewModel.onDismiss = onDismiss

        hostingView.layoutSubtreeIfNeeded()
        let contentSize = hostingView.fittingSize
        let panelSize = NSSize(
            width: min(max(contentSize.width, 90), maxWidth),
            height: max(contentSize.height, 30)
        )

        let origin = computeOrigin(for: panelSize, near: cursorRect)
        panel.setFrame(NSRect(origin: origin, size: panelSize), display: true)
        if !panel.isVisible {
            panel.orderFront(nil)
        }
        installOutsideClickMonitorIfNeeded()
    }

    func updateHoveredSelection(index: Int) {
        let activeCount: Int
        if viewModel.isExpanded, case .pack = viewModel.activeTab {
            activeCount = viewModel.packTerms.count
        } else {
            activeCount = viewModel.predictions.count
        }
        let clamped = min(max(0, index), max(0, activeCount - 1))
        if viewModel.highlightedIndex != clamped {
            viewModel.highlightedIndex = clamped
        }
    }

    func hide() {
        removeOutsideClickMonitor()
        viewModel.isExpanded = false
        viewModel.activeTab = .predictions
        viewModel.onSelectPredictionIndex = nil
        viewModel.onSelectPackTerm = nil
        viewModel.onHoverIndex = nil
        viewModel.onSelectTab = nil
        viewModel.onToggleExpanded = nil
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

    private func hasValidOnScreenRect(_ rect: NSRect) -> Bool {
        guard rect.origin != .zero || rect.size != .zero else { return false }
        guard rect.origin.x.isFinite && rect.origin.y.isFinite
                && rect.size.width.isFinite && rect.size.height.isFinite else {
            return false
        }
        let expanded = rect.insetBy(dx: -40, dy: -40)
        return NSScreen.screens.contains { $0.frame.intersects(expanded) }
    }

    private func targetVisibleFrame(near cursorRect: NSRect) -> NSRect {
        let anchorPoint: NSPoint
        if !hasValidOnScreenRect(cursorRect) {
            anchorPoint = NSEvent.mouseLocation
        } else {
            anchorPoint = cursorRect.origin
        }
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(anchorPoint) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        return targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func computeOrigin(for size: NSSize, near cursorRect: NSRect) -> NSPoint {
        let anchorRect: NSRect
        if !hasValidOnScreenRect(cursorRect) {
            let mouse = NSEvent.mouseLocation
            anchorRect = NSRect(x: mouse.x, y: mouse.y, width: 1, height: 18)
        } else {
            anchorRect = cursorRect
        }

        let visibleFrame = targetVisibleFrame(near: cursorRect)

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
