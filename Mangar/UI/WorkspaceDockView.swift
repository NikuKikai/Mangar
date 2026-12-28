import Combine
import SwiftUI
import UIKit

extension WorkspacePanelID {
    var title: String {
        switch self {
        case .tools: L10n.text("dock.panel.tools")
        case .navigator: L10n.text("导航")
        case .guides: L10n.text("dock.panel.guides")
        case .layers: L10n.text("图层")
        case .modifierKeys: L10n.text("dock.panel.modifiers")
        }
    }
}

@MainActor
final class WorkspaceDockStore: ObservableObject {
    static let storageKey = "Mangar.workspace.dockLayout.v1"
    @Published var layout: WorkspaceDockLayout {
        didSet { persist() }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           var decoded = try? JSONDecoder().decode(WorkspaceDockLayout.self, from: data) {
            decoded.normalize()
            self.layout = decoded
        } else {
            self.layout = .standard
        }
    }

    private let defaults: UserDefaults

    func reset() {
        layout = .standard
    }

    func toggleVisibility(_ panel: WorkspacePanelID) {
        guard panel.policy.canClose else { return }
        if layout.isVisible(panel) { layout.hide(panel) }
        else { layout.show(panel) }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(layout) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

private struct ActiveDockDrag {
    var source: DockDragSource
    var point: CGPoint
    var grabOffset: CGSize
    var floatingSize: CGSize
    var resolution: DockDropResolution?
}

private struct ActiveDividerDrag {
    var divider: DockDivider
    var initialThickness: CGFloat = 0
    var initialLengths: [CGFloat] = []
    var groupIDs: [UUID] = []
}

private struct ActiveFloatResize {
    var groupID: UUID
    var initialFrame: CGRect
}

struct WorkspaceDockView<CanvasContent: View, PanelContent: View>: View {
    @ObservedObject var store: WorkspaceDockStore
    var excludedFloating: Set<WorkspacePanelID> = []
    var dockedDisabled = false
    @ViewBuilder let canvas: () -> CanvasContent
    @ViewBuilder let panelContent: (WorkspacePanelID, DockGroupGeometry) -> PanelContent

    @State private var drag: ActiveDockDrag?
    @State private var dividerDrag: ActiveDividerDrag?
    @State private var floatResize: ActiveFloatResize?

    private static var panelBackground: Color { Color(red: 0.15, green: 0.16, blue: 0.17) }
    private static var headerBackground: Color { Color(red: 0.18, green: 0.19, blue: 0.20) }
    private static var separatorColor: Color { Color.black.opacity(0.45) }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let geometry = store.layout.geometry(in: bounds, excludingFloating: excludedFloating)
            ZStack(alignment: .topLeading) {
                // Canvas fills the remaining center area.
                canvas()
                    .frame(width: geometry.canvas.width, height: geometry.canvas.height)
                    .position(x: geometry.canvas.midX, y: geometry.canvas.midY)

                // Docked column backgrounds & separators.
                ForEach(geometry.columns, id: \.id) { column in
                    Self.panelBackground
                        .frame(width: column.frame.width, height: column.frame.height)
                        .position(x: column.frame.midX, y: column.frame.midY)
                        .allowsHitTesting(false)
                    Self.separatorColor
                        .frame(width: column.separator.width, height: column.separator.height)
                        .position(x: column.separator.midX, y: column.separator.midY)
                        .allowsHitTesting(false)
                }

                // Docked groups.
                ForEach(geometry.groups.filter { !$0.isFloating }, id: \.id) { groupGeometry in
                    if let group = store.layout.group(groupGeometry.id) {
                        dockedGroupView(group, geometry: groupGeometry, layoutGeometry: geometry)
                            .disabled(dockedDisabled)
                    }
                }

                // Resize dividers (and visible 1pt separators between stacked groups).
                ForEach(Array(geometry.dividers.enumerated()), id: \.offset) { _, divider in
                    if case .group = divider.kind {
                        Self.separatorColor
                            .frame(width: divider.dragsHorizontally ? DockMetrics.separator : divider.hit.width,
                                   height: divider.dragsHorizontally ? divider.hit.height : DockMetrics.separator)
                            .position(x: divider.hit.midX, y: divider.hit.midY)
                            .allowsHitTesting(false)
                    }
                    dividerHandle(divider, in: geometry)
                        .disabled(dockedDisabled)
                }

                // Floating groups (back to front).
                ForEach(geometry.groups.filter(\.isFloating).sorted { ($0.floatingIndex ?? 0) < ($1.floatingIndex ?? 0) }, id: \.id) { groupGeometry in
                    if let group = store.layout.group(groupGeometry.id),
                       let floating = store.layout.floating.first(where: { $0.id == group.id }) {
                        floatingGroupView(floating, geometry: groupGeometry, layoutGeometry: geometry)
                    }
                }

                // Drag preview and drop indicators.
                if let drag {
                    dragOverlay(drag, in: geometry)
                }
            }
            .coordinateSpace(name: "workspaceDock")
        }
        .immediateUI()
    }

    // MARK: - Docked group

    @ViewBuilder
    private func dockedGroupView(_ group: DockGroup, geometry: DockGroupGeometry, layoutGeometry: DockGeometry) -> some View {
        let isDraggingSource = drag?.source.group == group.id && drag?.source.wholeGroup == true
        VStack(spacing: 0) {
            groupHeader(group, geometry: geometry, layoutGeometry: layoutGeometry, isFloating: false)
            ZStack {
                Self.panelBackground
                panelContent(group.visiblePanel, geometry)
                    .environment(\.dockEdge, geometry.edge)
                    .frame(width: geometry.panel.width, height: geometry.panel.height)
            }
            .frame(width: geometry.content.width, height: geometry.content.height)
            .clipped()
        }
        .frame(width: geometry.frame.width, height: geometry.frame.height)
        .opacity(isDraggingSource ? 0.45 : 1)
        .position(x: geometry.frame.midX, y: geometry.frame.midY)
    }

    // MARK: - Floating group

    @ViewBuilder
    private func floatingGroupView(_ floating: FloatingDockGroup, geometry: DockGroupGeometry, layoutGeometry: DockGeometry) -> some View {
        let group = floating.group
        let isDraggingSource = drag?.source.group == group.id && drag?.source.wholeGroup == true
        let range = store.layout.floatingSizeRange(of: group)
        let resizable = range.width.upperBound > range.width.lowerBound || range.height.upperBound > range.height.lowerBound
        let cornerRadius = snappedCornerRadius(for: floating)
        let roundedCorners = snappedCorners(for: floating)

        VStack(spacing: 0) {
            if !group.notchHeader {
                groupHeader(group, geometry: geometry, layoutGeometry: layoutGeometry, isFloating: true)
            }
            ZStack {
                Self.panelBackground
                panelContent(group.visiblePanel, geometry)
                    .environment(\.dockEdge, nil)
                    .frame(width: geometry.content.width, height: geometry.content.height)
            }
            .frame(width: geometry.content.width, height: geometry.content.height)
            .clipped()
        }
        .overlay(alignment: .top) {
            if group.notchHeader {
                notchDragHandle(group, geometry: geometry, layoutGeometry: layoutGeometry, isFloating: true)
            }
        }
        .frame(width: geometry.frame.width, height: geometry.frame.height)
        .background(Self.panelBackground)
        .clipShape(UnevenRoundedRectangle(
            topLeadingRadius: roundedCorners.contains(.topLeft) ? cornerRadius : 0,
            bottomLeadingRadius: roundedCorners.contains(.bottomLeft) ? cornerRadius : 0,
            bottomTrailingRadius: roundedCorners.contains(.bottomRight) ? cornerRadius : 0,
            topTrailingRadius: roundedCorners.contains(.topRight) ? cornerRadius : 0
        ))
        .overlay {
            UnevenRoundedRectangle(
                topLeadingRadius: roundedCorners.contains(.topLeft) ? cornerRadius : 0,
                bottomLeadingRadius: roundedCorners.contains(.bottomLeft) ? cornerRadius : 0,
                bottomTrailingRadius: roundedCorners.contains(.bottomRight) ? cornerRadius : 0,
                topTrailingRadius: roundedCorners.contains(.topRight) ? cornerRadius : 0
            )
            .stroke(Color.white.opacity(0.22), lineWidth: 1)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottomTrailing) {
            if resizable {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
                    .highPriorityGesture(floatResizeGesture(groupID: group.id, currentFrame: geometry.frame, bounds: layoutGeometry.bounds))
            }
        }
        .shadow(color: .black.opacity(0.45), radius: 8, y: 4)
        .opacity(isDraggingSource ? 0.45 : 1)
        .position(x: geometry.frame.midX, y: geometry.frame.midY)
        .simultaneousGesture(TapGesture().onEnded { store.layout.bringToFront(group.id) })
    }

    private func snappedCornerRadius(for floating: FloatingDockGroup) -> CGFloat {
        guard floating.offset.width == 0 || floating.offset.height == 0 else { return 0 }
        return floating.group.visiblePanel.policy.snappedCornerRadius
    }

    private func snappedCorners(for floating: FloatingDockGroup) -> UIRectCorner {
        guard floating.offset.width == 0 && floating.offset.height == 0,
              floating.group.visiblePanel.policy.snappableCorners.contains(floating.corner) else { return [] }
        switch floating.corner {
        case .bottomLeading: return [.topRight]
        case .bottomTrailing: return [.topLeft]
        case .topLeading: return [.bottomRight]
        case .topTrailing: return [.bottomLeft]
        }
    }

    // MARK: - Group header

    @ViewBuilder
    private func notchDragHandle(_ group: DockGroup, geometry: DockGroupGeometry, layoutGeometry: DockGeometry, isFloating: Bool) -> some View {
        let width: CGFloat = 36
        let height: CGFloat = 14
        let origin = CGPoint(x: geometry.frame.midX - width / 2, y: geometry.frame.minY)
        ZStack {
            UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6)
                .fill(Self.headerBackground)
            UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6)
                .stroke(Color.white.opacity(0.22), lineWidth: 1)
            Capsule()
                .fill(Color.white.opacity(0.38))
                .frame(width: 18, height: 3)
        }
        .frame(width: width, height: height)
        .overlay {
            PencilDragHandle(
                origin: origin,
                onTap: isFloating ? { store.layout.bringToFront(group.id) } : nil,
                onChanged: { start, current in
                    handleDragChanged(source: DockDragSource(group: group.id, panels: group.panels, selected: group.visiblePanel, wholeGroup: true),
                                      groupFrame: geometry.frame, layoutGeometry: layoutGeometry, start: start, current: current)
                },
                onEnded: { current in
                    handleDragEnded(layoutGeometry: layoutGeometry, current: current)
                }
            )
        }
        .accessibilityLabel(group.visiblePanel.title)
    }

    @ViewBuilder
    private func groupHeader(_ group: DockGroup, geometry: DockGroupGeometry, layoutGeometry: DockGeometry, isFloating: Bool) -> some View {
        if group.compactHeader {
            ZStack {
                Self.headerBackground
                Capsule()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: min(26, max(14, geometry.frame.width - 12)), height: 3.5)
            }
            .frame(width: geometry.header.width, height: geometry.header.height)
            .overlay {
                PencilDragHandle(
                    origin: geometry.header.origin,
                    onTap: isFloating ? { store.layout.bringToFront(group.id) } : nil,
                    onChanged: { start, current in
                        handleDragChanged(source: DockDragSource(group: group.id, panels: group.panels, selected: group.visiblePanel, wholeGroup: true),
                                          groupFrame: geometry.frame, layoutGeometry: layoutGeometry, start: start, current: current)
                    },
                    onEnded: { current in
                        handleDragEnded(layoutGeometry: layoutGeometry, current: current)
                    }
                )
            }
            .accessibilityLabel(group.visiblePanel.title)
        } else {
            HStack(spacing: 0) {
                ForEach(group.panels, id: \.self) { panel in
                    let isSelected = panel == group.visiblePanel
                    Text(panel.title)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: geometry.header.height)
                        .background(isSelected ? Self.panelBackground : Color.clear)
                        .overlay {
                            GeometryReader { tabProxy in
                                PencilDragHandle(
                                    origin: tabProxy.frame(in: .named("workspaceDock")).origin,
                                    onTap: {
                                        if isFloating { store.layout.bringToFront(group.id) }
                                        store.layout.select(panel, in: group.id)
                                    },
                                    onChanged: { start, current in
                                        handleDragChanged(source: DockDragSource(group: group.id, panels: [panel], selected: panel, wholeGroup: group.panels.count == 1),
                                                          groupFrame: geometry.frame, layoutGeometry: layoutGeometry, start: start, current: current)
                                    },
                                    onEnded: { current in
                                        handleDragEnded(layoutGeometry: layoutGeometry, current: current)
                                    }
                                )
                            }
                        }
                }
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        GeometryReader { barProxy in
                            PencilDragHandle(
                                origin: barProxy.frame(in: .named("workspaceDock")).origin,
                                onTap: isFloating ? { store.layout.bringToFront(group.id) } : nil,
                                onChanged: { start, current in
                                    handleDragChanged(source: DockDragSource(group: group.id, panels: group.panels, selected: group.visiblePanel, wholeGroup: true),
                                                      groupFrame: geometry.frame, layoutGeometry: layoutGeometry, start: start, current: current)
                                },
                                onEnded: { current in
                                    handleDragEnded(layoutGeometry: layoutGeometry, current: current)
                                }
                            )
                        }
                    }
                if group.visiblePanel.policy.canClose {
                    Button {
                        store.layout.hide(group.visiblePanel)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: geometry.header.height, height: geometry.header.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ImmediateButtonStyle())
                    .accessibilityLabel(L10n.text("dock.action.closePanel"))
                }
            }
            .frame(width: geometry.header.width, height: geometry.header.height)
            .background(Self.headerBackground)
        }
    }

    // MARK: - Gestures

    private func handleDragChanged(source: DockDragSource, groupFrame: CGRect, layoutGeometry: DockGeometry, start: CGPoint, current: CGPoint) {
        if drag == nil {
            let floatingSize = store.layout.floatingSize(for: source)
            let grab = CGSize(
                width: min(max(start.x - groupFrame.minX, 12), floatingSize.width - 12),
                height: min(max(start.y - groupFrame.minY, 6), max(DockMetrics.headerHeight, 14))
            )
            let resolution = store.layout.resolveDrop(for: source, at: current, grabOffset: grab, floatingSize: floatingSize, in: layoutGeometry)
            drag = ActiveDockDrag(source: source, point: current, grabOffset: grab, floatingSize: floatingSize, resolution: resolution)
        } else if var active = drag {
            active.point = current
            active.resolution = store.layout.resolveDrop(for: active.source, at: current, grabOffset: active.grabOffset, floatingSize: active.floatingSize, in: layoutGeometry)
            drag = active
        }
    }

    private func handleDragEnded(layoutGeometry: DockGeometry, current: CGPoint) {
        guard let active = drag else { return }
        let resolution = store.layout.resolveDrop(for: active.source, at: current, grabOffset: active.grabOffset, floatingSize: active.floatingSize, in: layoutGeometry)
        drag = nil
        if let target = resolution?.target {
            store.layout.move(active.source, to: target)
        }
    }

    private func dividerHandle(_ divider: DockDivider, in geometry: DockGeometry) -> some View {
        Color.clear
            .frame(width: divider.hit.width, height: divider.hit.height)
            .contentShape(Rectangle())
            .position(x: divider.hit.midX, y: divider.hit.midY)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("workspaceDock"))
                    .onChanged { value in
                        if dividerDrag == nil {
                            switch divider.kind {
                            case .column(let columnID, let edge):
                                let thickness = store.layout[edge].first(where: { $0.id == columnID })?.thickness ?? 200
                                dividerDrag = ActiveDividerDrag(divider: divider, initialThickness: thickness)
                            case .group(let columnID, _):
                                let groupGeoms = geometry.groups.filter { $0.columnID == columnID }
                                let isSide = groupGeoms.first?.edge?.isSide ?? true
                                let lengths = groupGeoms.map { isSide ? $0.frame.height : $0.frame.width }
                                dividerDrag = ActiveDividerDrag(divider: divider, initialLengths: lengths, groupIDs: groupGeoms.map(\.id))
                            }
                        }
                        guard let active = dividerDrag else { return }
                        switch active.divider.kind {
                        case .column(let columnID, let edge):
                            let delta: CGFloat
                            switch edge {
                            case .leading: delta = value.translation.width
                            case .trailing: delta = -value.translation.width
                            case .top: delta = value.translation.height
                            case .bottom: delta = -value.translation.height
                            }
                            store.layout.setThickness(active.initialThickness + delta, column: columnID)
                        case .group(let columnID, let index):
                            guard index + 1 < active.initialLengths.count else { return }
                            let delta = active.divider.dragsHorizontally ? value.translation.width : value.translation.height
                            var lengths = active.initialLengths
                            let pair = lengths[index] + lengths[index + 1]
                            let first = min(max(lengths[index] + delta, 40), max(40, pair - 40))
                            lengths[index] = first
                            lengths[index + 1] = max(40, pair - first)
                            store.layout.setGroupLengths(lengths, column: columnID)
                        }
                    }
                    .onEnded { _ in dividerDrag = nil }
            )
    }

    private func floatResizeGesture(groupID: UUID, currentFrame: CGRect, bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("workspaceDock"))
            .onChanged { value in
                if floatResize == nil {
                    store.layout.bringToFront(groupID)
                    floatResize = ActiveFloatResize(groupID: groupID, initialFrame: currentFrame)
                }
                guard let active = floatResize else { return }
                var next = active.initialFrame
                next.size.width += value.translation.width
                next.size.height += value.translation.height
                store.layout.setFloatingFrame(next, group: groupID, in: bounds)
            }
            .onEnded { _ in floatResize = nil }
    }

    // MARK: - Drag overlay

    @ViewBuilder
    private func dragOverlay(_ drag: ActiveDockDrag, in geometry: DockGeometry) -> some View {
        let indicators = store.layout.indicators(for: drag.source, at: drag.point, in: geometry)
        ZStack(alignment: .topLeading) {
            if let preview = drag.resolution?.preview {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.22))
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 2))
                    .frame(width: preview.width, height: preview.height)
                    .position(x: preview.midX, y: preview.midY)
            } else {
                let ghost = CGRect(x: drag.point.x - drag.grabOffset.width,
                                   y: drag.point.y - drag.grabOffset.height,
                                   width: drag.floatingSize.width,
                                   height: drag.floatingSize.height)
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .overlay(Rectangle().stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                    .frame(width: ghost.width, height: ghost.height)
                    .position(x: ghost.midX, y: ghost.midY)
            }
            ForEach(Array(indicators.enumerated()), id: \.offset) { _, indicator in
                let active = drag.resolution?.indicator == indicator
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(active ? Color.accentColor : Color(red: 0.16, green: 0.17, blue: 0.18).opacity(0.92))
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(active ? Color.white : Color.white.opacity(0.45), lineWidth: 1)
                    indicatorIcon(indicator.glyph)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: indicator.rect.width, height: indicator.rect.height)
                .position(x: indicator.rect.midX, y: indicator.rect.midY)
            }
        }
        .allowsHitTesting(false)
    }

    private func indicatorIcon(_ glyph: DockIndicatorGlyph) -> Image {
        switch glyph {
        case .edge(.leading): Image(systemName: "sidebar.left")
        case .edge(.trailing): Image(systemName: "sidebar.right")
        case .edge(.top): Image(systemName: "rectangle.topthird.inset.filled")
        case .edge(.bottom): Image(systemName: "rectangle.bottomthird.inset.filled")
        case .tab: Image(systemName: "square.stack")
        }
    }
}

/// Captures Apple Pencil-only pan gestures for panel dragging while still
/// allowing finger or Pencil taps (e.g. switching tabs).
private struct PencilDragHandle: UIViewRepresentable {
    let origin: CGPoint
    let onTap: (() -> Void)?
    let onChanged: (CGPoint, CGPoint) -> Void
    let onEnded: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.require(toFail: pan)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject {
        var parent: PencilDragHandle
        private var startPoint: CGPoint = .zero

        init(parent: PencilDragHandle) { self.parent = parent }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            if recognizer.state == .ended { parent.onTap?() }
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                let local = recognizer.location(in: view)
                startPoint = CGPoint(x: parent.origin.x + local.x, y: parent.origin.y + local.y)
                parent.onChanged(startPoint, startPoint)
            case .changed:
                let t = recognizer.translation(in: view)
                let current = CGPoint(x: startPoint.x + t.x, y: startPoint.y + t.y)
                parent.onChanged(startPoint, current)
            case .ended, .cancelled, .failed:
                let t = recognizer.translation(in: view)
                let current = CGPoint(x: startPoint.x + t.x, y: startPoint.y + t.y)
                parent.onEnded(current)
            default:
                break
            }
        }
    }
}
