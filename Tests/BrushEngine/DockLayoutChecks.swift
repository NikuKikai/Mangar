import Foundation
import CoreGraphics

enum DockLayoutChecks {
    static func run() {
        let bounds = CGRect(x: 0, y: 0, width: 1024, height: 700)
        var layout = WorkspaceDockLayout.standard
        layout.normalize()
        precondition(layout == normalizedStandard(layout), "standard layout must already be normal")
        let geometry = layout.geometry(in: bounds)
        let tools = geometry.groups.first { layout.group($0.id)?.panels == [.tools] }!
        precondition(tools.frame.width == 40 && tools.frame.minX == 0)
        // The snapped modifier panel in the bottom-leading corner shortens the tool rail
        // without adding header height (its drag handle is an overlaid top-center notch).
        let modifierHeight = DockMetrics.modifierPanelSize
        precondition(abs(tools.frame.maxY - (700 - modifierHeight)) < 0.001)
        precondition(geometry.canvas == CGRect(x: 41, y: 0, width: 1024 - 40 - 1 - 224 - 1, height: 700))
        let navigator = geometry.groups.first { layout.group($0.id)?.panels == [.navigator] }!
        let guides = geometry.groups.first { layout.group($0.id)?.panels == [.guides] }!
        let layers = geometry.groups.first { layout.group($0.id)?.panels == [.layers] }!
        precondition(abs(navigator.frame.height + guides.frame.height + layers.frame.height + 2 - 700) < 0.001)
        precondition(navigator.frame.height > 120 && navigator.frame.height < 180)
        precondition(geometry.dividers.contains { if case .group = $0.kind { true } else { false } })
        precondition(!geometry.dividers.contains { $0.kind == .column(layout.leading[0].id, .leading) },
                     "fixed-width tool rail has no resize divider")
        let pagesGeometry = layout.geometry(in: bounds, excludingFloating: [.modifierKeys])
        precondition(pagesGeometry.groups.first { $0.id == tools.id }!.frame.maxY == 700)
        print("PASS Dock standard geometry, snapped corner inset and column distribution")

        let layersSource = source(layout, .layers)
        let layerChips = layout.indicators(for: layersSource, at: .zero, in: geometry)
        precondition(!layerChips.contains { if case .column(let edge, _) = $0.target { !edge.isSide } else { false } },
                     "layers never offer top/bottom docking")
        let navigatorChips = layout.indicators(for: source(layout, .navigator), at: .zero, in: geometry)
        precondition(navigatorChips.contains { $0.target == .column(.bottom, before: nil) })
        let toolChips = layout.indicators(for: source(layout, .tools), at: CGPoint(x: layers.content.midX, y: layers.content.midY), in: geometry)
        precondition(!toolChips.contains { if case .tab = $0.target { true } else { false } })
        precondition(!toolChips.contains { if case .split = $0.target { true } else { false } })
        let modifierSource = source(layout, .modifierKeys)
        let modifierChips = layout.indicators(for: modifierSource, at: .zero, in: geometry)
        precondition(modifierChips.isEmpty, "modifier keys never dock into columns or strips")
        let modifierFloatSize = layout.floatingSize(for: modifierSource)
        let modifierTopLeft = layout.resolveDrop(for: modifierSource, at: CGPoint(x: 20, y: 10),
                                                 grabOffset: CGSize(width: 12, height: 6),
                                                 floatingSize: modifierFloatSize, in: geometry)!
        precondition(modifierTopLeft.target == .float(.topLeading, offset: .zero, size: modifierFloatSize))
        let modifierRight = layout.resolveDrop(for: modifierSource, at: CGPoint(x: 1020 - modifierFloatSize.width, y: 10),
                                               grabOffset: .zero, floatingSize: modifierFloatSize, in: geometry)!
        if case .float(_, let offset, _) = modifierRight.target {
            precondition(offset.width > 0 && offset.height > 0, "modifier keys do not snap to right corners")
        } else { preconditionFailure("expected float") }
        let hoverLayers = layout.indicators(for: source(layout, .navigator), at: CGPoint(x: layers.content.midX, y: layers.content.midY), in: geometry)
        precondition(hoverLayers.contains { $0.target == .tab(layers.id) })
        precondition(hoverLayers.contains { $0.target == .split(layers.id, after: true) })
        print("PASS Dock indicators follow per-panel edge, tab and column policies")

        var moved = layout
        moved.move(layersSource, to: .column(.leading, before: nil))
        precondition(moved.leading.count == 2 && moved.leading[1].groups[0].panels == [.layers])
        precondition(moved.trailing.count == 1 && moved.trailing[0].groups.map(\.panels) == [[.navigator], [.guides]])
        var tabbed = layout
        tabbed.move(source(layout, .navigator), to: .tab(layers.id))
        precondition(tabbed.trailing[0].groups.count == 2 && tabbed.trailing[0].groups[1].panels == [.layers, .navigator])
        precondition(tabbed.trailing[0].groups[1].selected == .navigator)
        let tabbedGeometry = tabbed.geometry(in: bounds)
        let tabGroup = tabbedGeometry.group(tabbed.trailing[0].groups[1].id)!
        var single = DockDragSource(group: tabGroup.id, panels: [.layers], selected: .layers, wholeGroup: false)
        tabbed.move(single, to: .split(tabGroup.id, after: false))
        precondition(tabbed.trailing[0].groups.map(\.panels) == [[.guides], [.layers], [.navigator]])
        single.group = tabbed.trailing[0].groups[1].id
        print("PASS Dock moves to new columns, tab groups and splits")

        let far = CGPoint(x: 300, y: 100)
        let floatSize = layout.floatingSize(for: layersSource)
        let floatDrop = layout.resolveDrop(for: layersSource, at: far, grabOffset: CGSize(width: 20, height: 10),
                                           floatingSize: floatSize, in: geometry)!
        guard case .float(let corner, let offset, _) = floatDrop.target else { preconditionFailure("expected float") }
        precondition(corner == .topLeading && offset == CGSize(width: 280, height: 90))
        let corner2 = layout.resolveDrop(for: layersSource, at: CGPoint(x: 790, y: 690), grabOffset: CGSize(width: 20, height: 10),
                                         floatingSize: floatSize, in: geometry)!
        guard case .float(let snapCorner, let snapOffset, _) = corner2.target else { preconditionFailure("expected float") }
        precondition(snapCorner == .bottomTrailing && snapOffset == .zero)
        precondition(layout.resolveDrop(for: layersSource, at: CGPoint(x: layers.frame.midX + 50, y: layers.frame.midY + 120),
                                        grabOffset: .zero, floatingSize: floatSize, in: geometry) == nil,
                     "dropping onto the source group is a no-op")
        var floated = layout
        floated.move(layersSource, to: floatDrop.target)
        precondition(floated.floating.count == 2 && floated.trailing[0].groups.count == 2)
        let floatingLayers = floated.floating.last!.group
        var floatingMove = floated
        floatingMove.move(DockDragSource(group: floatingLayers.id, panels: [.layers], selected: .layers, wholeGroup: true),
                          to: .float(.topTrailing, offset: CGSize(width: 10, height: 10), size: CGSize(width: 260, height: 400)))
        precondition(floatingMove.floating.last!.id == floatingLayers.id && floatingMove.floating.last!.corner == .topTrailing)
        let floatingFrame = WorkspaceDockLayout.frame(of: floatingMove.floating.last!, in: bounds)
        precondition(floatingFrame == CGRect(x: 1024 - 10 - 260, y: 10, width: 260, height: 400))
        print("PASS Dock floating placement, corner snapping and self-drop cancellation")

        var hidden = layout
        hidden.hide(.navigator)
        hidden.hide(.tools)
        precondition(!hidden.contains(.navigator) && hidden.contains(.tools), "tools cannot be closed")
        hidden.show(.navigator)
        precondition(hidden.trailing[0].groups.map(\.panels) == [[.navigator], [.guides], [.layers]])
        precondition(abs(hidden.trailing[0].groups[0].weight - 1) < 0.001)
        print("PASS Dock hide/show restores panels to standard places")

        var broken = WorkspaceDockLayout()
        broken.top = [DockColumn(groups: [DockGroup(panels: [.layers, .navigator])], thickness: 200)]
        broken.trailing = [DockColumn(groups: [DockGroup(panels: [.navigator]), DockGroup(panels: [.tools, .layers])], thickness: .nan)]
        broken.hidden = [.tools, .tools]
        broken.normalize()
        let all = broken.allGroups.flatMap(\.panels)
        precondition(Set(all) == Set(WorkspacePanelID.allCases) && all.count == WorkspacePanelID.allCases.count)
        for edge in DockEdge.allCases {
            for column in broken[edge] {
                precondition(column.thickness.isFinite)
                for group in column.groups {
                    precondition(group.panels.allSatisfy { $0.policy.edges.contains(edge) })
                    precondition(group.panels.count == 1 || group.panels.allSatisfy { $0.policy.canTab })
                    precondition(column.groups.count == 1 || group.panels.allSatisfy { $0.policy.sharesColumn })
                }
            }
        }
        precondition(broken.hidden.isEmpty)
        let data = try! JSONEncoder().encode(moved)
        precondition(try! JSONDecoder().decode(WorkspaceDockLayout.self, from: data) == moved)
        print("PASS Dock layout normalization repairs policy violations and round-trips")

        let lengths = WorkspaceDockLayout.distribute(500, weights: [1, 1, 1], limits: [0...50, 100...1000, 0...1000])
        precondition(lengths == [50, 225, 225])
        let squeezed = WorkspaceDockLayout.distribute(100, weights: [1, 1], limits: [100...200, 100...200])
        precondition(squeezed == [50, 50])
        print("PASS Dock length distribution honours limits")
    }

    private static func source(_ layout: WorkspaceDockLayout, _ panel: WorkspacePanelID) -> DockDragSource {
        let group = layout.allGroups.first { $0.panels.contains(panel) }!
        return DockDragSource(group: group.id, panels: [panel], selected: panel, wholeGroup: group.panels.count == 1)
    }

    private static func normalizedStandard(_ layout: WorkspaceDockLayout) -> WorkspaceDockLayout {
        var copy = layout
        copy.normalize()
        return copy
    }
}
