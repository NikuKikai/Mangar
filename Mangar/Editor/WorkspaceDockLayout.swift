import Foundation
import CoreGraphics

// MARK: - Panels and docking policy

nonisolated enum DockEdge: String, Codable, CaseIterable, Sendable {
    case leading, trailing, top, bottom
    /// Side columns stack their groups vertically; top/bottom strips stack horizontally.
    var isSide: Bool { self == .leading || self == .trailing }
}

nonisolated enum WorkspacePanelID: String, Codable, CaseIterable, Sendable {
    case tools, navigator, guides, layers, modifierKeys
}

/// Per-panel docking capabilities. Thickness is the cross-axis size (width in a
/// side column, height in a top/bottom strip); length runs along the column and
/// excludes the group header.
nonisolated struct DockPanelPolicy: Sendable {
    var edges: Set<DockEdge>
    var canFloat = true
    /// May share a tab group with other panels.
    var canTab = true
    /// May be stacked with other groups in the same column.
    var sharesColumn = true
    var canClose = true
    /// Grip-only header for narrow panels.
    var compactHeader = false
    /// Top-center notch overlaid on the panel without adding header height.
    var notchHeader = false
    var sideThickness: ClosedRange<CGFloat>
    var sideLength: ClosedRange<CGFloat>
    var stripThickness: ClosedRange<CGFloat>
    var stripLength: ClosedRange<CGFloat>
    var defaultSideThickness: CGFloat
    var defaultStripThickness: CGFloat
    /// Content size when first floated (header excluded).
    var floatingSize: CGSize
    /// Corner radius applied to the floating corner diagonal to a snapped workspace corner.
    var snappedCornerRadius: CGFloat = 0
    /// Workspace corners this panel may snap flush to when dragged near them.
    var snappableCorners: Set<DockCorner> = Set(DockCorner.allCases)

    func thickness(side: Bool) -> ClosedRange<CGFloat> { side ? sideThickness : stripThickness }
    func length(side: Bool) -> ClosedRange<CGFloat> { side ? sideLength : stripLength }
    func defaultThickness(side: Bool) -> CGFloat { side ? defaultSideThickness : defaultStripThickness }
}

extension WorkspacePanelID {
    nonisolated var policy: DockPanelPolicy {
        let unbounded = CGFloat.infinity
        switch self {
        case .tools:
            return DockPanelPolicy(edges: [.leading, .trailing], canTab: false, sharesColumn: false,
                                   canClose: false, compactHeader: true,
                                   sideThickness: 40...40, sideLength: 240...unbounded,
                                   stripThickness: 40...40, stripLength: 240...unbounded,
                                   defaultSideThickness: 40, defaultStripThickness: 40,
                                   floatingSize: CGSize(width: 40, height: 420))
        case .navigator:
            return DockPanelPolicy(edges: Set(DockEdge.allCases),
                                   sideThickness: 180...420, sideLength: 100...420,
                                   stripThickness: 120...320, stripLength: 180...480,
                                   defaultSideThickness: 224, defaultStripThickness: 160,
                                   floatingSize: CGSize(width: 224, height: 164))
        case .guides:
            return DockPanelPolicy(edges: [.leading, .trailing],
                                   sideThickness: 180...420, sideLength: 32...180,
                                   stripThickness: 48...120, stripLength: 180...420,
                                   defaultSideThickness: 224, defaultStripThickness: 56,
                                   floatingSize: CGSize(width: 224, height: 108))
        case .layers:
            // Layer rows need height; top/bottom strips are deliberately excluded.
            return DockPanelPolicy(edges: [.leading, .trailing],
                                   sideThickness: 200...420, sideLength: 160...unbounded,
                                   stripThickness: 200...420, stripLength: 160...unbounded,
                                   defaultSideThickness: 224, defaultStripThickness: 224,
                                   floatingSize: CGSize(width: 240, height: 420))
        case .modifierKeys:
            let size = DockMetrics.modifierPanelSize
            return DockPanelPolicy(edges: [], canTab: false, sharesColumn: false,
                                   notchHeader: true,
                                   sideThickness: size...size, sideLength: size...size,
                                   stripThickness: size...size, stripLength: size...size,
                                   defaultSideThickness: size, defaultStripThickness: size,
                                   floatingSize: CGSize(width: size, height: size),
                                   snappedCornerRadius: 16,
                                   snappableCorners: [.topLeading, .bottomLeading])
        }
    }
}

nonisolated enum DockMetrics {
    static let headerHeight: CGFloat = 24
    static let compactHeaderHeight: CGFloat = 18
    static let separator: CGFloat = 1
    static let dividerHitWidth: CGFloat = 10
    static let indicatorSize: CGFloat = 30
    static let snapDistance: CGFloat = 16
    /// Mirrors `ModifierPanelMetrics.size` so the model stays UI-independent.
    static let modifierPanelSize: CGFloat = 128
    static let minimumCanvasExtent: CGFloat = 160
}

// MARK: - Layout model

nonisolated struct DockGroup: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var panels: [WorkspacePanelID]
    var selected: WorkspacePanelID
    var weight: CGFloat = 1

    init(id: UUID = UUID(), panels: [WorkspacePanelID], selected: WorkspacePanelID? = nil, weight: CGFloat = 1) {
        self.id = id
        self.panels = panels
        self.selected = selected ?? panels.first ?? .tools
        self.weight = weight
    }

    var visiblePanel: WorkspacePanelID { panels.contains(selected) ? selected : panels[0] }
    var compactHeader: Bool { panels.allSatisfy { $0.policy.compactHeader } }
    var notchHeader: Bool { panels.allSatisfy { $0.policy.notchHeader } }
    var headerHeight: CGFloat { notchHeader ? 0 : (compactHeader ? DockMetrics.compactHeaderHeight : DockMetrics.headerHeight) }
}

nonisolated struct DockColumn: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var groups: [DockGroup]
    var thickness: CGFloat
}

nonisolated enum DockCorner: String, Codable, CaseIterable, Sendable {
    case topLeading, topTrailing, bottomLeading, bottomTrailing
    var isLeading: Bool { self == .topLeading || self == .bottomLeading }
    var isTop: Bool { self == .topLeading || self == .topTrailing }
}

/// Floating groups are anchored to their nearest workspace corner so they keep
/// their relation to the edges when the window resizes. A zero offset on an axis
/// means the group is snapped flush to that edge.
nonisolated struct FloatingDockGroup: Codable, Equatable, Identifiable, Sendable {
    var group: DockGroup
    var corner: DockCorner
    var offset: CGSize
    /// Total size including the header.
    var size: CGSize
    var id: UUID { group.id }
}

nonisolated struct WorkspaceDockLayout: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var version = WorkspaceDockLayout.currentVersion
    var leading: [DockColumn] = []
    var trailing: [DockColumn] = []
    var top: [DockColumn] = []
    var bottom: [DockColumn] = []
    /// Back to front.
    var floating: [FloatingDockGroup] = []
    var hidden: [WorkspacePanelID] = []

    subscript(edge: DockEdge) -> [DockColumn] {
        get {
            switch edge {
            case .leading: leading
            case .trailing: trailing
            case .top: top
            case .bottom: bottom
            }
        }
        set {
            switch edge {
            case .leading: leading = newValue
            case .trailing: trailing = newValue
            case .top: top = newValue
            case .bottom: bottom = newValue
            }
        }
    }

    static var standard: WorkspaceDockLayout {
        var layout = WorkspaceDockLayout()
        layout.leading = [DockColumn(groups: [DockGroup(panels: [.tools])], thickness: 40)]
        layout.trailing = [DockColumn(groups: [DockGroup(panels: [.navigator], weight: 1),
                                               DockGroup(panels: [.guides], weight: 0.45),
                                               DockGroup(panels: [.layers], weight: 3.2)], thickness: 224)]
        layout.floating = [standardFloating(.modifierKeys)]
        return layout
    }

    private static func standardFloating(_ panel: WorkspacePanelID) -> FloatingDockGroup {
        let group = DockGroup(panels: [panel])
        let size = panel.policy.floatingSize
        return FloatingDockGroup(group: group, corner: .bottomLeading, offset: .zero,
                                 size: CGSize(width: size.width, height: size.height + group.headerHeight))
    }

    // MARK: Queries

    var allGroups: [DockGroup] {
        DockEdge.allCases.flatMap { self[$0].flatMap(\.groups) } + floating.map(\.group)
    }

    func contains(_ panel: WorkspacePanelID) -> Bool { allGroups.contains { $0.panels.contains(panel) } }
    func isVisible(_ panel: WorkspacePanelID) -> Bool { contains(panel) && !hidden.contains(panel) }

    func group(_ id: UUID) -> DockGroup? { allGroups.first { $0.id == id } }

    func location(of groupID: UUID) -> (edge: DockEdge, column: Int, group: Int)? {
        for edge in DockEdge.allCases {
            for (c, column) in self[edge].enumerated() {
                if let g = column.groups.firstIndex(where: { $0.id == groupID }) { return (edge, c, g) }
            }
        }
        return nil
    }

    static func combinedPolicy(_ panels: [WorkspacePanelID]) -> (edges: Set<DockEdge>, canTab: Bool, sharesColumn: Bool, canFloat: Bool) {
        let policies = panels.map(\.policy)
        let edges = policies.reduce(Set(DockEdge.allCases)) { $0.intersection($1.edges) }
        return (edges, policies.allSatisfy(\.canTab), policies.allSatisfy(\.sharesColumn), policies.allSatisfy(\.canFloat))
    }

    func thicknessRange(of column: DockColumn, on edge: DockEdge) -> ClosedRange<CGFloat> {
        let ranges = column.groups.flatMap(\.panels).map { $0.policy.thickness(side: edge.isSide) }
        let lower = ranges.map(\.lowerBound).max() ?? 0
        let upper = max(lower, ranges.map(\.upperBound).min() ?? lower)
        return lower...upper
    }

    func lengthRange(of group: DockGroup, on edge: DockEdge) -> ClosedRange<CGFloat> {
        let ranges = group.panels.map { $0.policy.length(side: edge.isSide) }
        let lower = ranges.map(\.lowerBound).max() ?? 0
        let upper = max(lower, ranges.map(\.upperBound).max() ?? lower)
        return (lower + group.headerHeight)...(upper + group.headerHeight)
    }

    /// Floating size limits use the side-column ranges.
    func floatingSizeRange(of group: DockGroup) -> (width: ClosedRange<CGFloat>, height: ClosedRange<CGFloat>) {
        let policies = group.panels.map(\.policy)
        let wLower = policies.map(\.sideThickness.lowerBound).max() ?? 0
        let wUpper = max(wLower, policies.map(\.sideThickness.upperBound).min() ?? wLower)
        let hLower = (policies.map(\.sideLength.lowerBound).max() ?? 0) + group.headerHeight
        let hUpper = max(hLower, (policies.map(\.sideLength.upperBound).max() ?? 0) + group.headerHeight)
        return (wLower...wUpper, hLower...hUpper)
    }

    // MARK: Mutations

    /// Moves the dragged panels to the drop target. Insert first, then remove the
    /// panels from their old places, so targets stay valid by identity.
    mutating func move(_ source: DockDragSource, to target: DockDropTarget) {
        if case .float(let corner, let offset, let size) = target, source.wholeGroup,
           let index = floating.firstIndex(where: { $0.id == source.group }) {
            var moved = floating.remove(at: index)
            moved.corner = corner
            moved.offset = offset
            moved.size = size
            floating.append(moved)
            return
        }
        let panels = source.panels
        var inserted = DockGroup(panels: panels, selected: source.selected)
        switch target {
        case .tab(let groupID):
            guard groupID != source.group || !source.wholeGroup else { return }
            mutateGroup(groupID) { group in
                for panel in panels where !group.panels.contains(panel) { group.panels.append(panel) }
                group.selected = source.selected
            }
            inserted.id = groupID
        case .split(let groupID, let after):
            guard let location = location(of: groupID) else { return }
            var columns = self[location.edge]
            let half = columns[location.column].groups[location.group].weight / 2
            columns[location.column].groups[location.group].weight = half
            inserted.weight = half
            columns[location.column].groups.insert(inserted, at: location.group + (after ? 1 : 0))
            self[location.edge] = columns
        case .column(let edge, let before):
            inserted.weight = 1
            let side = edge.isSide
            let thickness = panels.map { $0.policy.defaultThickness(side: side) }.max() ?? 200
            let column = DockColumn(groups: [inserted], thickness: thickness)
            var columns = self[edge]
            let index = before.flatMap { id in columns.firstIndex { $0.id == id } } ?? columns.count
            columns.insert(column, at: index)
            self[edge] = columns
        case .float(let corner, let offset, let size):
            floating.append(FloatingDockGroup(group: inserted, corner: corner, offset: offset, size: size))
        }
        remove(panels, except: inserted.id)
        prune()
    }

    mutating func select(_ panel: WorkspacePanelID, in groupID: UUID) {
        mutateGroup(groupID) { if $0.panels.contains(panel) { $0.selected = panel } }
    }

    mutating func bringToFront(_ groupID: UUID) {
        guard let index = floating.firstIndex(where: { $0.id == groupID }), index != floating.count - 1 else { return }
        floating.append(floating.remove(at: index))
    }

    mutating func setThickness(_ thickness: CGFloat, column columnID: UUID) {
        for edge in DockEdge.allCases {
            var columns = self[edge]
            guard let index = columns.firstIndex(where: { $0.id == columnID }) else { continue }
            let range = thicknessRange(of: columns[index], on: edge)
            columns[index].thickness = min(max(thickness, range.lowerBound), range.upperBound)
            self[edge] = columns
        }
    }

    /// Divider drags store the resulting lengths as relative weights.
    mutating func setGroupLengths(_ lengths: [CGFloat], column columnID: UUID) {
        for edge in DockEdge.allCases {
            var columns = self[edge]
            guard let index = columns.firstIndex(where: { $0.id == columnID }),
                  columns[index].groups.count == lengths.count else { continue }
            let total = max(lengths.reduce(0, +), 1)
            for g in lengths.indices { columns[index].groups[g].weight = max(lengths[g] / total, 0.001) }
            self[edge] = columns
        }
    }

    mutating func setFloatingFrame(_ frame: CGRect, group groupID: UUID, in bounds: CGRect) {
        guard let index = floating.firstIndex(where: { $0.id == groupID }) else { return }
        let range = floatingSizeRange(of: floating[index].group)
        var frame = frame
        frame.size.width = min(max(frame.width, range.width.lowerBound), range.width.upperBound)
        frame.size.height = min(max(frame.height, range.height.lowerBound), range.height.upperBound)
        let placement = Self.placement(for: frame, in: bounds, snap: false)
        floating[index].corner = placement.corner
        floating[index].offset = placement.offset
        floating[index].size = frame.size
    }

    mutating func hide(_ panel: WorkspacePanelID) {
        guard panel.policy.canClose else { return }
        remove([panel], except: nil)
        prune()
        if !hidden.contains(panel) { hidden.append(panel) }
    }

    /// Restores a panel near its standard place, reusing compatible columns.
    mutating func show(_ panel: WorkspacePanelID) {
        hidden.removeAll { $0 == panel }
        guard !contains(panel) else { return }
        let standard = Self.standard
        if let index = standard.floating.firstIndex(where: { $0.group.panels.contains(panel) }) {
            var group = standard.floating[index]
            group.group.id = UUID()
            floating.append(group)
            return
        }
        guard let home = standard.location(of: standard.allGroups.first { $0.panels.contains(panel) }!.id) else { return }
        let policy = panel.policy
        var columns = self[home.edge]
        if policy.sharesColumn,
           let c = columns.firstIndex(where: { $0.groups.flatMap(\.panels).allSatisfy { $0.policy.sharesColumn } }) {
            let standardOrder = standard[home.edge][home.column].groups.flatMap(\.panels)
            let rank = standardOrder.firstIndex(of: panel) ?? 0
            let position = columns[c].groups.firstIndex { group in
                group.panels.contains { (standardOrder.firstIndex(of: $0) ?? Int.max) > rank }
            } ?? columns[c].groups.count
            let weight = standard[home.edge][home.column].groups[home.group].weight
            let total = standard[home.edge][home.column].groups.map(\.weight).reduce(0, +)
            let existing = columns[c].groups.map(\.weight).reduce(0, +)
            columns[c].groups.insert(DockGroup(panels: [panel], weight: existing * weight / max(total - weight, 0.001)), at: position)
        } else {
            let column = DockColumn(groups: [DockGroup(panels: [panel])], thickness: policy.defaultThickness(side: home.edge.isSide))
            columns.insert(column, at: home.column == 0 ? 0 : columns.count)
        }
        self[home.edge] = columns
    }

    /// Repairs persisted layouts: drops unknown or duplicated panels and panels
    /// placed against their policy, then restores missing panels.
    mutating func normalize() {
        var seen = Set<WorkspacePanelID>()
        func clean(_ group: inout DockGroup, edge: DockEdge?, columnShared: Bool) {
            group.panels = group.panels.filter { panel in
                guard !seen.contains(panel), !hidden.contains(panel) else { return false }
                let policy = panel.policy
                if let edge, !policy.edges.contains(edge) { return false }
                if edge != nil, columnShared, !policy.sharesColumn { return false }
                if edge == nil, !policy.canFloat { return false }
                seen.insert(panel)
                return true
            }
            if group.panels.count > 1, !group.panels.allSatisfy({ $0.policy.canTab }) {
                // Keep the first panel; the rest are restored to their standard places.
                for panel in group.panels.dropFirst() { seen.remove(panel) }
                group.panels = Array(group.panels.prefix(1))
            }
            if !group.panels.isEmpty { group.selected = group.visiblePanel }
        }
        for edge in DockEdge.allCases {
            var columns = self[edge]
            for c in columns.indices {
                let shared = columns[c].groups.count > 1
                for g in columns[c].groups.indices { clean(&columns[c].groups[g], edge: edge, columnShared: shared) }
                if !columns[c].thickness.isFinite || columns[c].thickness <= 0 { columns[c].thickness = 200 }
            }
            self[edge] = columns
        }
        for f in floating.indices {
            clean(&floating[f].group, edge: nil, columnShared: false)
            if !floating[f].size.width.isFinite || !floating[f].size.height.isFinite {
                floating[f].size = CGSize(width: 240, height: 240)
            }
        }
        hidden = hidden.filter { $0.policy.canClose }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        prune()
        for panel in WorkspacePanelID.allCases where !contains(panel) && !hidden.contains(panel) { show(panel) }
        version = Self.currentVersion
    }

    private mutating func mutateGroup(_ id: UUID, _ change: (inout DockGroup) -> Void) {
        for edge in DockEdge.allCases {
            var columns = self[edge]
            for c in columns.indices {
                if let g = columns[c].groups.firstIndex(where: { $0.id == id }) {
                    change(&columns[c].groups[g])
                    self[edge] = columns
                    return
                }
            }
        }
        if let f = floating.firstIndex(where: { $0.id == id }) { change(&floating[f].group) }
    }

    private mutating func remove(_ panels: [WorkspacePanelID], except keep: UUID?) {
        func strip(_ group: inout DockGroup) {
            guard group.id != keep else { return }
            group.panels.removeAll { panels.contains($0) }
            if let first = group.panels.first, !group.panels.contains(group.selected) { group.selected = first }
        }
        for edge in DockEdge.allCases {
            var columns = self[edge]
            for c in columns.indices { for g in columns[c].groups.indices { strip(&columns[c].groups[g]) } }
            self[edge] = columns
        }
        for f in floating.indices { strip(&floating[f].group) }
    }

    private mutating func prune() {
        for edge in DockEdge.allCases {
            var columns = self[edge]
            for c in columns.indices { columns[c].groups.removeAll { $0.panels.isEmpty } }
            columns.removeAll { $0.groups.isEmpty }
            self[edge] = columns
        }
        floating.removeAll { $0.group.panels.isEmpty }
    }

    // MARK: Floating placement

    static func frame(of floating: FloatingDockGroup, in bounds: CGRect) -> CGRect {
        let width = min(floating.size.width, bounds.width)
        let height = min(floating.size.height, bounds.height)
        var x = floating.corner.isLeading ? bounds.minX + floating.offset.width : bounds.maxX - floating.offset.width - width
        var y = floating.corner.isTop ? bounds.minY + floating.offset.height : bounds.maxY - floating.offset.height - height
        x = min(max(x, bounds.minX), bounds.maxX - width)
        y = min(max(y, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Keeps the frame inside the bounds, optionally snaps to near edges/corners, and
    /// anchors it to the nearest corner.
    static func placement(for frame: CGRect, in bounds: CGRect, snap: Bool = true,
                          snappableCorners: Set<DockCorner> = Set(DockCorner.allCases)) -> (corner: DockCorner, offset: CGSize, frame: CGRect) {
        var frame = frame
        frame.size.width = min(frame.width, bounds.width)
        frame.size.height = min(frame.height, bounds.height)
        frame.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
        if snap {
            let d = DockMetrics.snapDistance
            let allowLeading = snappableCorners.contains(.topLeading) || snappableCorners.contains(.bottomLeading)
            let allowTrailing = snappableCorners.contains(.topTrailing) || snappableCorners.contains(.bottomTrailing)
            let nearLeading = allowLeading && (frame.minX - bounds.minX < d)
            let nearTrailing = allowTrailing && (bounds.maxX - frame.maxX < d)
            if nearLeading { frame.origin.x = bounds.minX }
            else if nearTrailing { frame.origin.x = bounds.maxX - frame.width }
            let allowTop = (nearLeading && snappableCorners.contains(.topLeading))
                || (nearTrailing && snappableCorners.contains(.topTrailing))
                || (!nearLeading && !nearTrailing && snappableCorners == Set(DockCorner.allCases))
            let allowBottom = (nearLeading && snappableCorners.contains(.bottomLeading))
                || (nearTrailing && snappableCorners.contains(.bottomTrailing))
                || (!nearLeading && !nearTrailing && snappableCorners == Set(DockCorner.allCases))
            if allowTop, frame.minY - bounds.minY < d { frame.origin.y = bounds.minY }
            else if allowBottom, bounds.maxY - frame.maxY < d { frame.origin.y = bounds.maxY - frame.height }
        }
        let leading = frame.midX <= bounds.midX
        let top = frame.midY <= bounds.midY
        let corner: DockCorner = top ? (leading ? .topLeading : .topTrailing) : (leading ? .bottomLeading : .bottomTrailing)
        let offset = CGSize(width: leading ? frame.minX - bounds.minX : bounds.maxX - frame.maxX,
                            height: top ? frame.minY - bounds.minY : bounds.maxY - frame.maxY)
        return (corner, offset, frame)
    }

    /// Proportional distribution honouring per-item limits. Items squeeze
    /// proportionally to their minimums when space is insufficient.
    static func distribute(_ total: CGFloat, weights: [CGFloat], limits: [ClosedRange<CGFloat>]) -> [CGFloat] {
        let count = weights.count
        guard count > 0 else { return [] }
        let minimum = limits.map(\.lowerBound).reduce(0, +)
        if minimum >= total {
            let scale = minimum > 0 ? max(total, 0) / minimum : 0
            return limits.map { $0.lowerBound * scale }
        }
        var result = [CGFloat?](repeating: nil, count: count)
        while true {
            let free = (0..<count).filter { result[$0] == nil }
            guard !free.isEmpty else { break }
            let remaining = total - result.compactMap { $0 }.reduce(0, +)
            let weightSum = free.map { max(weights[$0], 0.001) }.reduce(0, +)
            let shares = Dictionary(uniqueKeysWithValues: free.map { ($0, remaining * max(weights[$0], 0.001) / weightSum) })
            let low = free.filter { shares[$0]! < limits[$0].lowerBound }
            if !low.isEmpty { for i in low { result[i] = limits[i].lowerBound }; continue }
            let high = free.filter { shares[$0]! > limits[$0].upperBound }
            if !high.isEmpty { for i in high { result[i] = limits[i].upperBound }; continue }
            for i in free { result[i] = shares[i] }
        }
        return result.map { $0 ?? 0 }
    }
}

// MARK: - Geometry

nonisolated struct DockGroupGeometry: Equatable, Sendable {
    var id: UUID
    var frame: CGRect
    var header: CGRect
    var content: CGRect
    /// Visible panel frame inside the content, limited by the panel's own size range.
    var panel: CGRect
    var edge: DockEdge?
    var columnID: UUID?
    /// Position in `floating` (z-order) for floating groups.
    var floatingIndex: Int?
    var isFloating: Bool { floatingIndex != nil }
}

nonisolated struct DockColumnGeometry: Equatable, Sendable {
    var id: UUID
    var edge: DockEdge
    /// Full column frame; groups may be inset by snapped floating groups.
    var frame: CGRect
    var groupArea: CGRect
    /// The one-point line on the canvas side of the column.
    var separator: CGRect
    var thickness: ClosedRange<CGFloat>
}

nonisolated enum DockDividerKind: Equatable, Sendable {
    case column(UUID, DockEdge)
    /// Between `index` and `index + 1`.
    case group(column: UUID, index: Int)
}

nonisolated struct DockDivider: Equatable, Sendable {
    var kind: DockDividerKind
    var hit: CGRect
    /// True when the divider is dragged horizontally.
    var dragsHorizontally: Bool
}

nonisolated struct DockGeometry: Equatable, Sendable {
    var bounds: CGRect
    var canvas: CGRect
    /// Area between side columns, used by top/bottom strips.
    var sideInner: CGRect
    var columns: [DockColumnGeometry] = []
    var groups: [DockGroupGeometry] = []
    var dividers: [DockDivider] = []

    func group(_ id: UUID) -> DockGroupGeometry? { groups.first { $0.id == id } }
    func column(_ id: UUID) -> DockColumnGeometry? { columns.first { $0.id == id } }
}

extension WorkspaceDockLayout {
    func geometry(in bounds: CGRect, excludingFloating excluded: Set<WorkspacePanelID> = []) -> DockGeometry {
        var geometry = DockGeometry(bounds: bounds, canvas: bounds, sideInner: bounds)
        let separator = DockMetrics.separator
        let hit = DockMetrics.dividerHitWidth

        var floatingFrames: [(FloatingDockGroup, CGRect, Int)] = []
        for (index, group) in floating.enumerated() where !Set(group.group.panels).isSubset(of: excluded) {
            floatingFrames.append((group, Self.frame(of: group, in: bounds), index))
        }

        var area = bounds
        func reserve(_ edge: DockEdge, _ column: DockColumn) -> (CGRect, CGRect, ClosedRange<CGFloat>) {
            let range = thicknessRange(of: column, on: edge)
            let available = (edge.isSide ? area.width : area.height) - DockMetrics.minimumCanvasExtent - separator
            let thickness = max(0, min(min(max(column.thickness, range.lowerBound), range.upperBound), available))
            let frame: CGRect, line: CGRect
            switch edge {
            case .leading:
                frame = CGRect(x: area.minX, y: area.minY, width: thickness, height: area.height)
                line = CGRect(x: frame.maxX, y: area.minY, width: separator, height: area.height)
                area.origin.x += thickness + separator; area.size.width -= thickness + separator
            case .trailing:
                frame = CGRect(x: area.maxX - thickness, y: area.minY, width: thickness, height: area.height)
                line = CGRect(x: frame.minX - separator, y: area.minY, width: separator, height: area.height)
                area.size.width -= thickness + separator
            case .top:
                frame = CGRect(x: area.minX, y: area.minY, width: area.width, height: thickness)
                line = CGRect(x: area.minX, y: frame.maxY, width: area.width, height: separator)
                area.origin.y += thickness + separator; area.size.height -= thickness + separator
            case .bottom:
                frame = CGRect(x: area.minX, y: area.maxY - thickness, width: area.width, height: thickness)
                line = CGRect(x: area.minX, y: frame.minY - separator, width: area.width, height: separator)
                area.size.height -= thickness + separator
            }
            area.size.width = max(area.width, 0); area.size.height = max(area.height, 0)
            return (frame, line, range)
        }

        var placed: [(DockEdge, DockColumn, CGRect, CGRect, ClosedRange<CGFloat>)] = []
        for edge in [DockEdge.leading, .trailing] {
            for column in self[edge] { let r = reserve(edge, column); placed.append((edge, column, r.0, r.1, r.2)) }
        }
        geometry.sideInner = area
        for edge in [DockEdge.top, .bottom] {
            for column in self[edge] { let r = reserve(edge, column); placed.append((edge, column, r.0, r.1, r.2)) }
        }
        geometry.canvas = area

        for (edge, column, frame, line, range) in placed {
            // Floating groups snapped flush to a workspace edge push docked groups aside
            // (e.g. the modifier keys in the bottom-leading corner shorten the tool rail).
            var start = edge.isSide ? frame.minY : frame.minX
            var end = edge.isSide ? frame.maxY : frame.maxX
            for (floatingGroup, floatFrame, _) in floatingFrames {
                if edge.isSide, floatingGroup.offset.height == 0,
                   floatFrame.minX < frame.maxX, floatFrame.maxX > frame.minX {
                    if floatingGroup.corner.isTop { start = max(start, floatFrame.maxY) } else { end = min(end, floatFrame.minY) }
                } else if !edge.isSide, floatingGroup.offset.width == 0,
                          floatFrame.minY < frame.maxY, floatFrame.maxY > frame.minY {
                    if floatingGroup.corner.isLeading { start = max(start, floatFrame.maxX) } else { end = min(end, floatFrame.minX) }
                }
            }
            end = max(start, end)
            let groupArea = edge.isSide
                ? CGRect(x: frame.minX, y: start, width: frame.width, height: end - start)
                : CGRect(x: start, y: frame.minY, width: end - start, height: frame.height)
            geometry.columns.append(DockColumnGeometry(id: column.id, edge: edge, frame: frame, groupArea: groupArea,
                                                       separator: line, thickness: range))
            if range.upperBound > range.lowerBound {
                geometry.dividers.append(DockDivider(kind: .column(column.id, edge),
                    hit: line.insetBy(dx: edge.isSide ? -(hit - separator) / 2 : 0, dy: edge.isSide ? 0 : -(hit - separator) / 2),
                    dragsHorizontally: edge.isSide))
            }

            let side = edge.isSide
            let span = side ? groupArea.height : groupArea.width
            let gaps = CGFloat(max(column.groups.count - 1, 0)) * separator
            let lengths = Self.distribute(span - gaps, weights: column.groups.map(\.weight),
                                          limits: column.groups.map { lengthRange(of: $0, on: edge) })
            var cursor = side ? groupArea.minY : groupArea.minX
            for (index, group) in column.groups.enumerated() {
                let length = lengths[index]
                let groupFrame = side
                    ? CGRect(x: groupArea.minX, y: cursor, width: groupArea.width, height: length)
                    : CGRect(x: cursor, y: groupArea.minY, width: length, height: groupArea.height)
                geometry.groups.append(groupGeometry(group, frame: groupFrame, edge: edge, columnID: column.id, floatingIndex: nil))
                cursor += length
                if index < column.groups.count - 1 {
                    let line = side
                        ? CGRect(x: groupArea.minX, y: cursor, width: groupArea.width, height: separator)
                        : CGRect(x: cursor, y: groupArea.minY, width: separator, height: groupArea.height)
                    geometry.dividers.append(DockDivider(kind: .group(column: column.id, index: index),
                        hit: line.insetBy(dx: side ? 0 : -(hit - separator) / 2, dy: side ? -(hit - separator) / 2 : 0),
                        dragsHorizontally: !side))
                    cursor += separator
                }
            }
        }
        for (floatingGroup, frame, index) in floatingFrames {
            geometry.groups.append(groupGeometry(floatingGroup.group, frame: frame, edge: nil, columnID: nil, floatingIndex: index))
        }
        return geometry
    }

    private func groupGeometry(_ group: DockGroup, frame: CGRect, edge: DockEdge?, columnID: UUID?, floatingIndex: Int?) -> DockGroupGeometry {
        let headerHeight = min(group.headerHeight, frame.height)
        let header = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: headerHeight)
        let content = CGRect(x: frame.minX, y: header.maxY, width: frame.width, height: max(0, frame.height - headerHeight))
        var panel = content
        if let edge {
            let policy = group.visiblePanel.policy
            let maxThickness = policy.thickness(side: edge.isSide).upperBound
            let maxLength = policy.length(side: edge.isSide).upperBound
            if edge.isSide {
                panel.size.width = min(content.width, maxThickness)
                panel.origin.x = content.midX - panel.width / 2
                panel.size.height = min(content.height, maxLength)
            } else {
                panel.size.height = min(content.height, maxThickness)
                panel.origin.y = content.midY - panel.height / 2
                panel.size.width = min(content.width, maxLength)
            }
        }
        return DockGroupGeometry(id: group.id, frame: frame, header: header, content: content, panel: panel,
                                 edge: edge, columnID: columnID, floatingIndex: floatingIndex)
    }
}

// MARK: - Drag and drop

nonisolated struct DockDragSource: Equatable, Sendable {
    var group: UUID
    var panels: [WorkspacePanelID]
    var selected: WorkspacePanelID
    /// The whole group moves (header drag, or a tab of a single-panel group).
    var wholeGroup: Bool
}

nonisolated enum DockDropTarget: Equatable, Sendable {
    case tab(UUID)
    case split(UUID, after: Bool)
    /// New column on `edge`, inserted before (outside of) `before`; nil means innermost.
    case column(DockEdge, before: UUID?)
    case float(DockCorner, offset: CGSize, size: CGSize)
}

nonisolated enum DockIndicatorGlyph: Equatable, Sendable {
    case edge(DockEdge)
    case tab
}

nonisolated struct DockIndicator: Equatable, Sendable {
    var rect: CGRect
    var target: DockDropTarget
    var preview: CGRect
    var glyph: DockIndicatorGlyph
}

nonisolated struct DockDropResolution: Equatable, Sendable {
    var target: DockDropTarget
    var preview: CGRect
    var indicator: DockIndicator?
}

extension WorkspaceDockLayout {
    /// The group a drop would interact with: floating groups first (front to back).
    func hoveredGroup(at point: CGPoint, in geometry: DockGeometry, excluding source: DockDragSource) -> DockGroupGeometry? {
        let floatingHits = geometry.groups.filter { $0.isFloating && $0.frame.contains(point) }
            .sorted { ($0.floatingIndex ?? 0) > ($1.floatingIndex ?? 0) }
        let docked = geometry.groups.filter { !$0.isFloating && $0.frame.contains(point) }
        guard let hit = floatingHits.first ?? docked.first else { return nil }
        if source.wholeGroup, hit.id == source.group { return nil }
        return hit
    }

    /// Visible drop indicators. Only targets the dragged panels' policies allow
    /// are offered, so the indicators themselves communicate the permissions.
    func indicators(for source: DockDragSource, at point: CGPoint, in geometry: DockGeometry) -> [DockIndicator] {
        let policy = Self.combinedPolicy(source.panels)
        let size = DockMetrics.indicatorSize
        let bounds = geometry.bounds
        func chip(_ center: CGPoint) -> CGRect { CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size) }
        func previewThickness(_ edge: DockEdge) -> CGFloat {
            source.panels.map { $0.policy.defaultThickness(side: edge.isSide) }.max() ?? 200
        }
        var result: [DockIndicator] = []

        for edge in DockEdge.allCases where policy.edges.contains(edge) {
            let t = previewThickness(edge)
            let center: CGPoint, preview: CGRect
            switch edge {
            case .leading:
                center = CGPoint(x: bounds.minX + 8 + size / 2, y: bounds.midY)
                preview = CGRect(x: bounds.minX, y: bounds.minY, width: t, height: bounds.height)
            case .trailing:
                center = CGPoint(x: bounds.maxX - 8 - size / 2, y: bounds.midY)
                preview = CGRect(x: bounds.maxX - t, y: bounds.minY, width: t, height: bounds.height)
            case .top:
                center = CGPoint(x: bounds.midX, y: bounds.minY + 8 + size / 2)
                preview = CGRect(x: geometry.sideInner.minX, y: bounds.minY, width: geometry.sideInner.width, height: t)
            case .bottom:
                center = CGPoint(x: bounds.midX, y: bounds.maxY - 8 - size / 2)
                preview = CGRect(x: geometry.sideInner.minX, y: bounds.maxY - t, width: geometry.sideInner.width, height: t)
            }
            result.append(DockIndicator(rect: chip(center), target: .column(edge, before: self[edge].first?.id),
                                        preview: preview, glyph: .edge(edge)))
        }

        for edge in DockEdge.allCases where policy.edges.contains(edge) {
            let columns = self[edge]
            for (index, column) in columns.enumerated() {
                guard let frame = geometry.column(column.id)?.frame else { continue }
                let next = index + 1 < columns.count ? columns[index + 1].id : nil
                let t = previewThickness(edge)
                let center: CGPoint, preview: CGRect
                switch edge {
                case .leading:
                    center = CGPoint(x: frame.maxX + 4 + size / 2, y: frame.midY + size + 14)
                    preview = CGRect(x: frame.maxX, y: frame.minY, width: t, height: frame.height)
                case .trailing:
                    center = CGPoint(x: frame.minX - 4 - size / 2, y: frame.midY + size + 14)
                    preview = CGRect(x: frame.minX - t, y: frame.minY, width: t, height: frame.height)
                case .top:
                    center = CGPoint(x: frame.midX + size + 14, y: frame.maxY + 4 + size / 2)
                    preview = CGRect(x: frame.minX, y: frame.maxY, width: frame.width, height: t)
                case .bottom:
                    center = CGPoint(x: frame.midX + size + 14, y: frame.minY - 4 - size / 2)
                    preview = CGRect(x: frame.minX, y: frame.minY - t, width: frame.width, height: t)
                }
                result.append(DockIndicator(rect: chip(center), target: .column(edge, before: next),
                                            preview: preview, glyph: .edge(edge)))
            }
        }

        guard let hovered = hoveredGroup(at: point, in: geometry, excluding: source),
              let group = group(hovered.id) else { return result }
        let center = CGPoint(x: hovered.content.midX, y: hovered.content.midY)
        let groupTabs = group.panels.allSatisfy { $0.policy.canTab }
        let edgeAllowed = hovered.edge.map { policy.edges.contains($0) } ?? true
        if policy.canTab, groupTabs, edgeAllowed, hovered.id != source.group {
            result.append(DockIndicator(rect: chip(center), target: .tab(hovered.id), preview: hovered.frame, glyph: .tab))
        }
        if let edge = hovered.edge, edgeAllowed, policy.sharesColumn,
           let columnID = hovered.columnID, let column = self[edge].first(where: { $0.id == columnID }),
           column.groups.flatMap(\.panels).allSatisfy({ $0.policy.sharesColumn }) {
            let step = size + 6
            let frame = hovered.frame
            if edge.isSide {
                result.append(DockIndicator(rect: chip(CGPoint(x: center.x, y: center.y - step)), target: .split(hovered.id, after: false),
                                            preview: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height / 2), glyph: .edge(.top)))
                result.append(DockIndicator(rect: chip(CGPoint(x: center.x, y: center.y + step)), target: .split(hovered.id, after: true),
                                            preview: CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: frame.height / 2), glyph: .edge(.bottom)))
            } else {
                result.append(DockIndicator(rect: chip(CGPoint(x: center.x - step, y: center.y)), target: .split(hovered.id, after: false),
                                            preview: CGRect(x: frame.minX, y: frame.minY, width: frame.width / 2, height: frame.height), glyph: .edge(.leading)))
                result.append(DockIndicator(rect: chip(CGPoint(x: center.x + step, y: center.y)), target: .split(hovered.id, after: true),
                                            preview: CGRect(x: frame.midX, y: frame.minY, width: frame.width / 2, height: frame.height), glyph: .edge(.trailing)))
            }
        }
        return result
    }

    /// Resolves the drop: an indicator under the pointer wins; otherwise the
    /// panels float (with edge snapping). Dropping onto the source itself is a no-op.
    func resolveDrop(for source: DockDragSource, at point: CGPoint, grabOffset: CGSize, floatingSize: CGSize,
                     in geometry: DockGeometry) -> DockDropResolution? {
        let candidates = indicators(for: source, at: point, in: geometry)
        if let hit = candidates.last(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(point) }) {
            return DockDropResolution(target: hit.target, preview: hit.preview, indicator: hit)
        }
        if let own = geometry.group(source.group), !own.isFloating, own.frame.contains(point) { return nil }
        if let own = geometry.group(source.group), own.isFloating, !source.wholeGroup, own.frame.contains(point) { return nil }
        guard Self.combinedPolicy(source.panels).canFloat else { return nil }
        let ghost = CGRect(x: point.x - grabOffset.width, y: point.y - grabOffset.height,
                           width: floatingSize.width, height: floatingSize.height)
        let snappable = source.panels.reduce(Set(DockCorner.allCases)) { $0.intersection($1.policy.snappableCorners) }
        let placement = Self.placement(for: ghost, in: geometry.bounds, snappableCorners: snappable)
        return DockDropResolution(target: .float(placement.corner, offset: placement.offset, size: placement.frame.size),
                                  preview: placement.frame, indicator: nil)
    }

    /// Size used when the source floats: kept for floating groups, policy default otherwise.
    func floatingSize(for source: DockDragSource) -> CGSize {
        if source.wholeGroup, let floating = floating.first(where: { $0.id == source.group }) { return floating.size }
        let group = DockGroup(panels: source.panels)
        let width = source.panels.map { $0.policy.floatingSize.width }.max() ?? 200
        let height = source.panels.map { $0.policy.floatingSize.height }.max() ?? 200
        return CGSize(width: width, height: height + group.headerHeight)
    }
}
