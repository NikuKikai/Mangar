import SwiftUI

enum DrawingGuideHandle: Equatable {
    case origin
    case lineAngle
    case ellipseRadiusX
    case ellipseRadiusY
    case cameraOrbit
    case horizonShift
    case horizonRoll
    case edgeSegmentPoint(index: Int, isB: Bool)
}

/// Pure visual overlay for Drawing Guides (line, ellipse, 3D camera perspective grid,
/// and sketch-aligned perspective edge pairs). All Pencil editing & 2-finger viewport
/// gestures are routed by `CanvasSurface`.
struct DrawingGuideOverlay: View {
    @ObservedObject var session: EditorSession

    static let hitRadius: CGFloat = 22

    var body: some View {
        let _ = session.viewportRevision
        let guides = session.page.guides.filter { $0.isEnabled || ($0.id == session.editingGuide?.id) }
        if !guides.isEmpty {
            let geometry = session.renderer.viewportGeometry
            let refSpan = Double(max(session.page.width, session.page.height))
            Canvas { context, size in
                for guide in guides {
                    let isEditing = guide.id == session.editingGuide?.id
                    let baseColor = isEditing ? Color.purple : Color.cyan.opacity(0.75)
                    switch guide.kind {
                    case .line:
                        drawLine(guide, context: &context, size: size, geometry: geometry, color: baseColor, editing: isEditing)
                    case .ellipse:
                        drawEllipse(guide, context: &context, geometry: geometry, color: baseColor, editing: isEditing)
                    case .perspectiveGrid:
                        drawPerspectiveGrid(guide, context: &context, geometry: geometry, refSpan: refSpan, color: baseColor, editing: isEditing)
                    case .perspectiveEdges:
                        drawPerspectiveEdges(guide, context: &context, geometry: geometry, color: baseColor, editing: isEditing)
                    case .symmetry:
                        drawLine(guide, context: &context, size: size, geometry: geometry, color: isEditing ? .purple : Color.purple.opacity(0.75), editing: isEditing)
                    }
                }
            }
            .allowsHitTesting(false)
            .immediateUI()
        }
    }

    private func drawLine(_ guide: DrawingGuide, context: inout GraphicsContext, size: CGSize,
                          geometry: CanvasViewportGeometry, color: Color, editing: Bool) {
        let far: CGFloat = max(size.width, size.height) * 4 / max(geometry.zoom, 0.05)
        let dx = CGFloat(cos(guide.angle)) * far, dy = CGFloat(sin(guide.angle)) * far
        let p0 = geometry.viewPoint(CGPoint(x: guide.origin.x - dx, y: guide.origin.y - dy))
        let p1 = geometry.viewPoint(CGPoint(x: guide.origin.x + dx, y: guide.origin.y + dy))
        var path = Path(); path.move(to: p0); path.addLine(to: p1)
        context.stroke(path, with: .color(color), lineWidth: 1.0)
        if editing {
            let o = geometry.viewPoint(guide.origin)
            let h = Self.lineAngleHandle(guide, geometry: geometry)
            drawHandle(at: o, context: &context, color: color)
            drawHandle(at: h, context: &context, color: .orange)
        }
    }

    private func drawEllipse(_ guide: DrawingGuide, context: inout GraphicsContext,
                             geometry: CanvasViewportGeometry, color: Color, editing: Bool) {
        let steps = 72
        var path = Path()
        let c = cos(guide.angle), s = sin(guide.angle)
        for i in 0...steps {
            let t = Double(i) / Double(steps) * .pi * 2
            let ex = guide.radiusX * cos(t), ey = guide.radiusY * sin(t)
            let pt = CGPoint(x: Double(guide.origin.x) + ex * c - ey * s,
                             y: Double(guide.origin.y) + ex * s + ey * c)
            let sp = geometry.viewPoint(pt)
            if i == 0 { path.move(to: sp) } else { path.addLine(to: sp) }
        }
        context.stroke(path, with: .color(color), lineWidth: 1.0)
        if editing {
            drawHandle(at: geometry.viewPoint(guide.origin), context: &context, color: color)
            drawHandle(at: Self.ellipseHandle(guide, isX: true, geometry: geometry), context: &context, color: .orange)
            drawHandle(at: Self.ellipseHandle(guide, isX: false, geometry: geometry), context: &context, color: .orange)
        }
    }

    private func drawPerspectiveGrid(_ guide: DrawingGuide, context: inout GraphicsContext,
                                     geometry: CanvasViewportGeometry, refSpan: Double,
                                     color: Color, editing: Bool) {
        let visibleCanvas = geometry.canvasBounds
        let gridAlpha: Double = editing ? 0.65 : 0.40
        let grouped = guide.axisGroupedGridSegments(referenceSpan: refSpan,
                                                    visibleBounds: visibleCanvas,
                                                    canvasFilterBounds: session.page.boundary.finiteRect)

        var xPath = Path()
        for (a, b) in grouped.x { xPath.move(to: geometry.viewPoint(a)); xPath.addLine(to: geometry.viewPoint(b)) }
        context.stroke(xPath, with: .color(Color.red.opacity(gridAlpha)), lineWidth: 0.85)

        var yPath = Path()
        for (a, b) in grouped.y { yPath.move(to: geometry.viewPoint(a)); yPath.addLine(to: geometry.viewPoint(b)) }
        context.stroke(yPath, with: .color(Color.green.opacity(gridAlpha)), lineWidth: 0.85)

        var zPath = Path()
        for (a, b) in grouped.z { zPath.move(to: geometry.viewPoint(a)); zPath.addLine(to: geometry.viewPoint(b)) }
        context.stroke(zPath, with: .color(Color.blue.opacity(gridAlpha)), lineWidth: 0.85)

        // Bold RGB coordinate axes through the 3D origin (0, 0, 0) extending to vanishing points
        let axes = guide.axisSegments(referenceSpan: refSpan)
        let axisAlpha: Double = editing ? 0.95 : 0.70
        if let (a, b) = axes.x {
            var p = Path(); p.move(to: geometry.viewPoint(a)); p.addLine(to: geometry.viewPoint(b))
            context.stroke(p, with: .color(Color.red.opacity(axisAlpha)), lineWidth: 1.6)
        }
        if let (a, b) = axes.y {
            var p = Path(); p.move(to: geometry.viewPoint(a)); p.addLine(to: geometry.viewPoint(b))
            context.stroke(p, with: .color(Color.green.opacity(axisAlpha)), lineWidth: 1.6)
        }
        if let (a, b) = axes.z {
            var p = Path(); p.move(to: geometry.viewPoint(a)); p.addLine(to: geometry.viewPoint(b))
            context.stroke(p, with: .color(Color.blue.opacity(axisAlpha)), lineWidth: 1.6)
        }

        // 3D origin marker
        let originScreen = geometry.viewPoint(guide.origin)
        let dot = CGRect(x: originScreen.x - 4, y: originScreen.y - 4, width: 8, height: 8)
        context.fill(Path(ellipseIn: dot), with: .color(.white))
        context.stroke(Path(ellipseIn: dot), with: .color(.black.opacity(0.8)), lineWidth: 1.2)

        // Horizon line + 2D screen-space center shift handle & roll handle
        if let (h0, h1) = guide.horizonLine(referenceSpan: refSpan) {
            let s0 = geometry.viewPoint(h0), s1 = geometry.viewPoint(h1)
            var horizon = Path()
            horizon.move(to: s0); horizon.addLine(to: s1)
            context.stroke(horizon, with: .color(Color.orange.opacity(editing ? 0.95 : 0.55)),
                           style: StrokeStyle(lineWidth: editing ? 1.3 : 1.0, dash: [5, 4]))
            if editing {
                let handles: (mid: CGPoint, roll: CGPoint)?
                if let lockedMid = Self.lockedHorizonMidScreen {
                    let dx = s1.x - s0.x, dy = s1.y - s0.y
                    let len = max(hypot(dx, dy), 1e-4)
                    handles = (lockedMid, CGPoint(x: lockedMid.x + (dx / len) * 120, y: lockedMid.y + (dy / len) * 120))
                } else {
                    handles = Self.horizonScreenHandles(s0: s0, s1: s1, viewRect: geometry.viewRect)
                }
                if let (mid, rollPt) = handles {
                    let shiftRect = CGRect(x: mid.x - 5, y: mid.y - 5, width: 10, height: 10)
                    context.fill(Path(ellipseIn: shiftRect), with: .color(.orange))
                    context.stroke(Path(ellipseIn: shiftRect), with: .color(.white), lineWidth: 1.2)
                    drawHandle(at: rollPt, context: &context, color: .orange)
                }
            }
        }
    }

    static func guideColor(for index: Int) -> Color {
        switch index % 3 {
        case 0: .red
        case 1: .green
        default: .blue
        }
    }

    private func drawPerspectiveEdges(_ guide: DrawingGuide, context: inout GraphicsContext,
                                      geometry: CanvasViewportGeometry, color: Color, editing: Bool) {
        let baseColor = Self.guideColor(for: guide.colorIndex)
        let segs = guide.resolvedEdgeSegments
        let vp = guide.fittedVanishingPoint()

        // High-contrast fitted perspective rays through each control segment's midpoint
        if let vp {
            let rayAlpha: Double = editing ? 0.65 : 0.42
            var rays = Path()
            let far: CGFloat = 20000
            for seg in segs {
                let mid = CGPoint(x: (seg.a.x + seg.b.x) * 0.5, y: (seg.a.y + seg.b.y) * 0.5)
                if vp.z != 0 {
                    let vpPt = CGPoint(x: vp.x, y: vp.y)
                    let dx = mid.x - vpPt.x, dy = mid.y - vpPt.y
                    let len = max(hypot(dx, dy), 1e-4)
                    let farEnd = CGPoint(x: vpPt.x + (dx / len) * far, y: vpPt.y + (dy / len) * far)
                    rays.move(to: geometry.viewPoint(vpPt))
                    rays.addLine(to: geometry.viewPoint(farEnd))
                } else {
                    let dx = CGFloat(vp.x) * far, dy = CGFloat(vp.y) * far
                    rays.move(to: geometry.viewPoint(CGPoint(x: mid.x - dx, y: mid.y - dy)))
                    rays.addLine(to: geometry.viewPoint(CGPoint(x: mid.x + dx, y: mid.y + dy)))
                }
            }
            context.stroke(rays, with: .color(baseColor.opacity(rayAlpha)), lineWidth: 0.95)

            // Prominent vanishing point target marker (display-only)
            if vp.z != 0 {
                let vpScreen = geometry.viewPoint(CGPoint(x: vp.x, y: vp.y))
                let ring = CGRect(x: vpScreen.x - 6, y: vpScreen.y - 6, width: 12, height: 12)
                var cross = Path()
                cross.move(to: CGPoint(x: vpScreen.x - 10, y: vpScreen.y))
                cross.addLine(to: CGPoint(x: vpScreen.x + 10, y: vpScreen.y))
                cross.move(to: CGPoint(x: vpScreen.x, y: vpScreen.y - 10))
                cross.addLine(to: CGPoint(x: vpScreen.x, y: vpScreen.y + 10))
                context.stroke(Path(ellipseIn: ring), with: .color(baseColor), lineWidth: 1.5)
                context.stroke(cross, with: .color(baseColor), lineWidth: 1.2)
            }
        }

        // User-positioned control segments + handles
        for seg in segs {
            let a = geometry.viewPoint(seg.a), b = geometry.viewPoint(seg.b)
            var p = Path(); p.move(to: a); p.addLine(to: b)
            context.stroke(p, with: .color(baseColor.opacity(editing ? 0.95 : 0.7)), lineWidth: editing ? 1.8 : 1.2)
            if editing {
                drawHandle(at: a, context: &context, color: baseColor)
                drawHandle(at: b, context: &context, color: baseColor)
            }
        }
    }

    private func drawHandle(at pt: CGPoint, context: inout GraphicsContext, color: Color) {
        let r = CGRect(x: pt.x - 4.5, y: pt.y - 4.5, width: 9, height: 9)
        context.fill(Path(ellipseIn: r), with: .color(.white))
        context.stroke(Path(ellipseIn: r), with: .color(color), lineWidth: 1.5)
    }

    // MARK: - Handle hit testing & dragging

    private static func lineAngleHandle(_ guide: DrawingGuide, geometry: CanvasViewportGeometry) -> CGPoint {
        let o = geometry.viewPoint(guide.origin)
        let dir = geometry.viewPoint(CGPoint(x: guide.origin.x + CGFloat(cos(guide.angle)) * 100,
                                             y: guide.origin.y + CGFloat(sin(guide.angle)) * 100))
        let dx = dir.x - o.x, dy = dir.y - o.y
        let len = max(hypot(dx, dy), 1e-4)
        return CGPoint(x: o.x + dx / len * 60, y: o.y + dy / len * 60)
    }

    private static func ellipseHandle(_ guide: DrawingGuide, isX: Bool, geometry: CanvasViewportGeometry) -> CGPoint {
        let c = cos(guide.angle), s = sin(guide.angle)
        let lx = isX ? guide.radiusX : 0
        let ly = isX ? 0 : guide.radiusY
        return geometry.viewPoint(CGPoint(x: Double(guide.origin.x) + lx * c - ly * s,
                                          y: Double(guide.origin.y) + lx * s + ly * c))
    }

    /// Locked 2D screen-space horizon midpoint while actively rotating roll so handles never jump mid-drag.
    static var lockedHorizonMidScreen: CGPoint?
    static var lockedHorizonPivotCanvas: CGPoint?

    /// Returns the 2D foot of the perpendicular from the viewport center to the horizon line
    /// (smoothly continuous under pan/zoom/roll) and the roll handle 120pt beside it.
    static func horizonScreenHandles(s0: CGPoint, s1: CGPoint, viewRect: CGRect) -> (mid: CGPoint, roll: CGPoint)? {
        guard CanvasViewportGeometry.clipSegment(s0, s1, to: viewRect) != nil else { return nil }
        let dx = s1.x - s0.x, dy = s1.y - s0.y
        let len = max(hypot(dx, dy), 1e-4)
        let ux = dx / len, uy = dy / len
        let vc = CGPoint(x: viewRect.midX, y: viewRect.midY)
        let proj = (vc.x - s0.x) * ux + (vc.y - s0.y) * uy
        let foot = CGPoint(x: s0.x + ux * proj, y: s0.y + uy * proj)
        let roll = CGPoint(x: foot.x + ux * 120, y: foot.y + uy * 120)
        return (foot, roll)
    }

    static func hitTest(_ screenPt: CGPoint, guide: DrawingGuide, geometry: CanvasViewportGeometry,
                        refSpan: Double = 2000, orbitModifier: Bool = false) -> DrawingGuideHandle {
        switch guide.kind {
        case .line, .symmetry:
            if hypot(screenPt.x - lineAngleHandle(guide, geometry: geometry).x,
                     screenPt.y - lineAngleHandle(guide, geometry: geometry).y) <= hitRadius {
                return .lineAngle
            }
            return .origin
        case .ellipse:
            let hx = ellipseHandle(guide, isX: true, geometry: geometry)
            let hy = ellipseHandle(guide, isX: false, geometry: geometry)
            if hypot(screenPt.x - hx.x, screenPt.y - hx.y) <= hitRadius { return .ellipseRadiusX }
            if hypot(screenPt.x - hy.x, screenPt.y - hy.y) <= hitRadius { return .ellipseRadiusY }
            return .origin
        case .perspectiveGrid:
            if orbitModifier { return .origin }
            if let (h0, h1) = guide.horizonLine(referenceSpan: refSpan) {
                let s0 = geometry.viewPoint(h0), s1 = geometry.viewPoint(h1)
                if let (mid, rollPt) = horizonScreenHandles(s0: s0, s1: s1, viewRect: geometry.viewRect) {
                    if hypot(screenPt.x - rollPt.x, screenPt.y - rollPt.y) <= hitRadius {
                        lockedHorizonMidScreen = mid
                        lockedHorizonPivotCanvas = geometry.canvasPoint(mid)
                        return .horizonRoll
                    }
                    if hypot(screenPt.x - mid.x, screenPt.y - mid.y) <= hitRadius { return .horizonShift }
                }
            }
            let originScreen = geometry.viewPoint(guide.origin)
            if hypot(screenPt.x - originScreen.x, screenPt.y - originScreen.y) <= hitRadius {
                return .origin
            }
            return .cameraOrbit
        case .perspectiveEdges:
            for (i, seg) in guide.resolvedEdgeSegments.enumerated() {
                if hypot(screenPt.x - geometry.viewPoint(seg.a).x, screenPt.y - geometry.viewPoint(seg.a).y) <= hitRadius {
                    return .edgeSegmentPoint(index: i, isB: false)
                }
                if hypot(screenPt.x - geometry.viewPoint(seg.b).x, screenPt.y - geometry.viewPoint(seg.b).y) <= hitRadius {
                    return .edgeSegmentPoint(index: i, isB: true)
                }
            }
            return .origin
        }
    }

    static func applyDrag(handle: DrawingGuideHandle, initial: DrawingGuide,
                          startScreen: CGPoint, currentScreen: CGPoint,
                          startCanvas: CGPoint, currentCanvas: CGPoint,
                          shift: Bool, refSpan: Double = 2000) -> DrawingGuide {
        var next = initial
        let dx = currentCanvas.x - startCanvas.x
        let dy = currentCanvas.y - startCanvas.y
        switch handle {
        case .origin:
            if next.kind == .perspectiveEdges {
                var segs = initial.resolvedEdgeSegments
                for i in segs.indices {
                    segs[i].a = CGPoint(x: segs[i].a.x + dx, y: segs[i].a.y + dy)
                    segs[i].b = CGPoint(x: segs[i].b.x + dx, y: segs[i].b.y + dy)
                }
                next.guideSegments = segs
                next.edgePairs = []
            } else {
                next.origin = CGPoint(x: initial.origin.x + dx, y: initial.origin.y + dy)
            }
        case .lineAngle:
            var angle = atan2(Double(currentCanvas.y - initial.origin.y), Double(currentCanvas.x - initial.origin.x))
            if shift {
                let step = Double.pi / 12 // 15°
                angle = (angle / step).rounded() * step
            }
            next.angle = angle
        case .ellipseRadiusX:
            let vx = Double(currentCanvas.x - initial.origin.x), vy = Double(currentCanvas.y - initial.origin.y)
            next.radiusX = max(20, hypot(vx, vy))
            var angle = atan2(vy, vx)
            if shift { angle = (angle / (.pi / 12)).rounded() * (.pi / 12) }
            next.angle = angle
        case .ellipseRadiusY:
            let vx = Double(currentCanvas.x - initial.origin.x), vy = Double(currentCanvas.y - initial.origin.y)
            next.radiusY = max(12, hypot(vx, vy))
        case .cameraOrbit:
            let sx = Double(currentScreen.x - startScreen.x)
            let sy = Double(currentScreen.y - startScreen.y)
            next.yaw = initial.yaw + sx * 0.006
            next.pitch = min(max(initial.pitch + sy * 0.005, -1.2), 1.35)
        case .horizonShift:
            // Translate horizon 1:1 along its normal without rotating the camera.
            if let (_, dir) = initial.horizonGeometry(referenceSpan: refSpan) {
                let nx = -dir.y, ny = dir.x
                let proj = dx * nx + dy * ny
                next.origin = CGPoint(x: initial.origin.x + nx * proj, y: initial.origin.y + ny * proj)
            } else {
                next.origin = CGPoint(x: initial.origin.x, y: initial.origin.y + dy)
            }
        case .horizonRoll:
            // Canvas Y points down while camera Y points up, so increasing canvas angle by +delta
            // corresponds to changing `guide.angle` by -delta while rotating `origin` by +delta around `pivotCanvas`.
            let pivotCanvas = lockedHorizonPivotCanvas ?? initial.origin
            let a0 = atan2(Double(startCanvas.y - pivotCanvas.y), Double(startCanvas.x - pivotCanvas.x))
            let a1 = atan2(Double(currentCanvas.y - pivotCanvas.y), Double(currentCanvas.x - pivotCanvas.x))
            var delta = a1 - a0
            if shift {
                let step = Double.pi / 12
                let snapped = ((initial.angle - delta) / step).rounded() * step
                delta = initial.angle - snapped
            }
            let ox = Double(initial.origin.x - pivotCanvas.x)
            let oy = Double(initial.origin.y - pivotCanvas.y)
            let c = cos(delta), s = sin(delta)
            next.angle = initial.angle - delta
            next.origin = CGPoint(x: Double(pivotCanvas.x) + ox * c - oy * s,
                                  y: Double(pivotCanvas.y) + ox * s + oy * c)
        case .edgeSegmentPoint(let index, let isB):
            var segs = initial.resolvedEdgeSegments
            guard segs.indices.contains(index) else { return next }
            if isB { segs[index].b = currentCanvas } else { segs[index].a = currentCanvas }
            next.guideSegments = segs
            next.edgePairs = []
        }
        return next
    }
}
