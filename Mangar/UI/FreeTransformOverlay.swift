import SwiftUI

/// Pure visual overlay for Free Transform: draws the 4-corner bounding quad,
/// corner/edge scale handles, and a top-center rotation handle in screen space.
/// All Pencil drag input and two-finger viewport gestures are handled by `CanvasSurface`.
struct FreeTransformOverlay: View {
    @ObservedObject var session: EditorSession

    static let handleHitRadius: CGFloat = 22
    static let rotateStemLength: CGFloat = 22
    private let handleVisualSize: CGFloat = 7

    var body: some View {
        let _ = session.viewportRevision
        if let state = session.freeTransform {
            let geometry = session.renderer.viewportGeometry
            let offset = session.renderer.layerOffset(state.layerID)
            let screenCorners = state.corners.map { geometry.viewPoint(CGPoint(x: $0.x + offset.x, y: $0.y + offset.y)) }
            let screenMidpoints = state.edgeMidpoints.map { geometry.viewPoint(CGPoint(x: $0.x + offset.x, y: $0.y + offset.y)) }
            let rotatePoint = Self.rotationHandleScreenPoint(corners: screenCorners)

            Canvas { context, _ in
                guard screenCorners.count == 4 else { return }
                var outline = Path()
                outline.move(to: screenCorners[0])
                for i in 1..<4 { outline.addLine(to: screenCorners[i]) }
                outline.closeSubpath()

                let topMid = screenMidpoints[0]
                var stem = Path()
                stem.move(to: topMid)
                stem.addLine(to: rotatePoint)

                context.stroke(outline, with: .color(.black.opacity(0.45)), lineWidth: 1.5)
                context.stroke(outline, with: .color(.accentColor), lineWidth: 1.0)
                context.stroke(stem, with: .color(.black.opacity(0.45)), lineWidth: 1.5)
                context.stroke(stem, with: .color(.accentColor), lineWidth: 1.0)

                if state.mode != .perspective {
                    for pt in screenMidpoints {
                        let rect = CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)
                        context.fill(Path(rect), with: .color(.white))
                        context.stroke(Path(rect), with: .color(.accentColor), lineWidth: 1.0)
                    }
                }

                for pt in screenCorners {
                    let rect = CGRect(x: pt.x - handleVisualSize / 2, y: pt.y - handleVisualSize / 2,
                                      width: handleVisualSize, height: handleVisualSize)
                    context.fill(Path(rect), with: .color(state.mode == .perspective ? .orange : .white))
                    context.stroke(Path(rect), with: .color(.accentColor), lineWidth: 1.0)
                }

                let rotRect = CGRect(x: rotatePoint.x - 4.5, y: rotatePoint.y - 4.5, width: 9, height: 9)
                context.fill(Path(ellipseIn: rotRect), with: .color(.white))
                context.stroke(Path(ellipseIn: rotRect), with: .color(.accentColor), lineWidth: 1.0)
            }
            .allowsHitTesting(false)
            .immediateUI()
        }
    }

    static func rotationHandleScreenPoint(corners: [CGPoint]) -> CGPoint {
        guard corners.count == 4 else { return .zero }
        let topMid = CGPoint(x: (corners[0].x + corners[1].x) * 0.5, y: (corners[0].y + corners[1].y) * 0.5)
        let dx = corners[1].x - corners[0].x
        let dy = corners[1].y - corners[0].y
        let len = hypot(dx, dy)
        guard len > 1e-3 else { return CGPoint(x: topMid.x, y: topMid.y - rotateStemLength) }
        let nx = dy / len
        let ny = -dx / len
        return CGPoint(x: topMid.x + nx * rotateStemLength, y: topMid.y + ny * rotateStemLength)
    }

    static func hitTest(_ point: CGPoint, state: FreeTransformState,
                        geometry: CanvasViewportGeometry, offset: CGPoint) -> FreeTransformHandle {
        let corners = state.corners.map { geometry.viewPoint(CGPoint(x: $0.x + offset.x, y: $0.y + offset.y)) }
        let midpoints = state.edgeMidpoints.map { geometry.viewPoint(CGPoint(x: $0.x + offset.x, y: $0.y + offset.y)) }
        let rotatePoint = rotationHandleScreenPoint(corners: corners)
        if hypot(point.x - rotatePoint.x, point.y - rotatePoint.y) <= handleHitRadius { return .rotate }
        for (i, c) in corners.enumerated() where hypot(point.x - c.x, point.y - c.y) <= handleHitRadius {
            return .corner(i)
        }
        if state.mode != .perspective {
            for (i, m) in midpoints.enumerated() where hypot(point.x - m.x, point.y - m.y) <= handleHitRadius {
                return .edge(i)
            }
        }
        return .body
    }
}
