import Foundation
import CoreGraphics
import simd

nonisolated enum FreeTransformMode: Int, CaseIterable, Sendable {
    case proportional = 0
    case free = 1
    case perspective = 2

    var title: String {
        switch self {
        case .proportional: L10n.text("transform.mode.proportional")
        case .free: L10n.text("transform.mode.free")
        case .perspective: L10n.text("transform.mode.perspective")
        }
    }
}

nonisolated enum FreeTransformHandle: Equatable, Sendable {
    case corner(Int)      // 0: TL, 1: TR, 2: BR, 3: BL
    case edge(Int)        // 0: Top, 1: Right, 2: Bottom, 3: Left
    case rotate
    case body
}

/// Interactive 4-corner free transform state in layer-local canvas coordinates.
/// Supports translation, scaling, rotation, flipping, and 4-corner perspective
/// distortion via a single homography matrix.
nonisolated struct FreeTransformState: Equatable, Sendable {
    let layerID: UUID
    let target: LayerEditTarget
    let sourceBounds: CGRect
    /// Four corners in order: top-left, top-right, bottom-right, bottom-left.
    var corners: [CGPoint]
    var mode: FreeTransformMode = .proportional

    init(layerID: UUID, target: LayerEditTarget, sourceBounds: CGRect) {
        self.layerID = layerID
        self.target = target
        self.sourceBounds = sourceBounds
        self.corners = [
            CGPoint(x: sourceBounds.minX, y: sourceBounds.minY),
            CGPoint(x: sourceBounds.maxX, y: sourceBounds.minY),
            CGPoint(x: sourceBounds.maxX, y: sourceBounds.maxY),
            CGPoint(x: sourceBounds.minX, y: sourceBounds.maxY),
        ]
    }

    var center: CGPoint {
        CGPoint(
            x: (corners[0].x + corners[1].x + corners[2].x + corners[3].x) * 0.25,
            y: (corners[0].y + corners[1].y + corners[2].y + corners[3].y) * 0.25
        )
    }

    var edgeMidpoints: [CGPoint] {
        (0..<4).map { i in
            let a = corners[i], b = corners[(i + 1) % 4]
            return CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
        }
    }

    var destinationBounds: CGRect {
        let xs = corners.map(\.x), ys = corners.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .zero }
        return CGRect(x: floor(minX), y: floor(minY), width: ceil(maxX) - floor(minX), height: ceil(maxY) - floor(minY))
    }

    var isIdentity: Bool {
        let initial = FreeTransformState(layerID: layerID, target: target, sourceBounds: sourceBounds).corners
        return zip(corners, initial).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-4 }
    }

    mutating func reset() {
        corners = FreeTransformState(layerID: layerID, target: target, sourceBounds: sourceBounds).corners
    }

    mutating func translate(dx: CGFloat, dy: CGFloat) {
        for i in 0..<4 { corners[i] = CGPoint(x: corners[i].x + dx, y: corners[i].y + dy) }
    }

    mutating func rotate(by radians: CGFloat, around pivot: CGPoint? = nil) {
        let c = pivot ?? center
        let cosA = cos(radians), sinA = sin(radians)
        for i in 0..<4 {
            let dx = corners[i].x - c.x, dy = corners[i].y - c.y
            corners[i] = CGPoint(x: c.x + dx * cosA - dy * sinA, y: c.y + dx * sinA + dy * cosA)
        }
    }

    mutating func flipHorizontal() {
        let cx = center.x
        for i in 0..<4 { corners[i].x = 2 * cx - corners[i].x }
    }

    mutating func flipVertical() {
        let cy = center.y
        for i in 0..<4 { corners[i].y = 2 * cy - corners[i].y }
    }

    /// Applies a handle drag from `initial` state.
    /// Modifiers follow Photoshop / CSP conventions:
    /// - `preserveAspect` (Shift): toggles aspect lock on corner scale, constrains body move to 45° axes, snaps rotation to 15° steps.
    /// - `fromCenter` (Option): scales symmetrically around the quad center.
    /// - `temporaryPerspective` (Command): temporarily drags a single corner independently.
    mutating func applyDrag(handle: FreeTransformHandle, from start: CGPoint, to current: CGPoint,
                            initial: FreeTransformState, preserveAspect: Bool = false,
                            fromCenter: Bool = false, temporaryPerspective: Bool = false) {
        switch handle {
        case .body:
            var dx = current.x - start.x
            var dy = current.y - start.y
            if preserveAspect {
                let angle = atan2(dy, dx)
                let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
                let dist = hypot(dx, dy)
                dx = cos(snapped) * dist
                dy = sin(snapped) * dist
            }
            corners = initial.corners.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
        case .rotate:
            let c = initial.center
            let a0 = atan2(start.y - c.y, start.x - c.x)
            let a1 = atan2(current.y - c.y, current.x - c.x)
            var delta = a1 - a0
            if preserveAspect {
                let step = CGFloat.pi / 12 // 15°
                delta = (delta / step).rounded() * step
            }
            var next = initial
            next.rotate(by: delta, around: c)
            corners = next.corners
        case .corner(let idx):
            if mode == .perspective || temporaryPerspective {
                corners = initial.corners
                corners[idx] = CGPoint(x: initial.corners[idx].x + (current.x - start.x),
                                       y: initial.corners[idx].y + (current.y - start.y))
            } else {
                let oppIdx = (idx + 2) % 4
                let adj1 = (idx + 1) % 4
                let adj2 = (idx + 3) % 4
                let pivot = fromCenter ? initial.center : initial.corners[oppIdx]
                let ref1 = fromCenter ? CGPoint(x: (initial.corners[idx].x + initial.corners[adj1].x) * 0.5,
                                                y: (initial.corners[idx].y + initial.corners[adj1].y) * 0.5) : initial.corners[adj1]
                let ref2 = fromCenter ? CGPoint(x: (initial.corners[idx].x + initial.corners[adj2].x) * 0.5,
                                                y: (initial.corners[idx].y + initial.corners[adj2].y) * 0.5) : initial.corners[adj2]
                let uVec = CGPoint(x: ref1.x - pivot.x, y: ref1.y - pivot.y)
                let vVec = CGPoint(x: ref2.x - pivot.x, y: ref2.y - pivot.y)
                let det = uVec.x * vVec.y - uVec.y * vVec.x
                guard abs(det) > 1e-6 else { return }
                let target = CGPoint(x: initial.corners[idx].x + (current.x - start.x) - pivot.x,
                                     y: initial.corners[idx].y + (current.y - start.y) - pivot.y)
                var su = (target.x * vVec.y - target.y * vVec.x) / det
                var sv = (uVec.x * target.y - uVec.y * target.x) / det
                let lockAspect = mode == .proportional ? !preserveAspect : preserveAspect
                if lockAspect {
                    let s = abs(su) >= abs(sv) ? su : sv
                    su = s; sv = s
                }
                if abs(su) < 0.02 { su = su < 0 ? -0.02 : 0.02 }
                if abs(sv) < 0.02 { sv = sv < 0 ? -0.02 : 0.02 }
                if fromCenter {
                    let c = initial.center
                    let dx = uVec.x * su, dy = uVec.y * su
                    let ex = vVec.x * sv, ey = vVec.y * sv
                    var next = initial.corners
                    next[idx] = CGPoint(x: c.x + dx + ex, y: c.y + dy + ey)
                    next[adj1] = CGPoint(x: c.x + dx - ex, y: c.y + dy - ey)
                    next[adj2] = CGPoint(x: c.x - dx + ex, y: c.y - dy + ey)
                    next[oppIdx] = CGPoint(x: c.x - dx - ex, y: c.y - dy - ey)
                    corners = next
                } else {
                    var next = initial.corners
                    next[adj1] = CGPoint(x: pivot.x + uVec.x * su, y: pivot.y + uVec.y * su)
                    next[adj2] = CGPoint(x: pivot.x + vVec.x * sv, y: pivot.y + vVec.y * sv)
                    next[idx] = CGPoint(x: pivot.x + uVec.x * su + vVec.x * sv, y: pivot.y + uVec.y * su + vVec.y * sv)
                    corners = next
                }
            }
        case .edge(let edgeIdx):
            let a = edgeIdx, b = (edgeIdx + 1) % 4
            let oppA = (edgeIdx + 3) % 4, oppB = (edgeIdx + 2) % 4
            let mid = initial.edgeMidpoints[edgeIdx]
            let oppMid = initial.edgeMidpoints[(edgeIdx + 2) % 4]
            let pivotMid = fromCenter ? initial.center : oppMid
            let axis = CGPoint(x: mid.x - pivotMid.x, y: mid.y - pivotMid.y)
            let lenSq = axis.x * axis.x + axis.y * axis.y
            guard lenSq > 1e-6 else { return }
            let delta = CGPoint(x: current.x - start.x, y: current.y - start.y)
            let proj = (delta.x * axis.x + delta.y * axis.y) / lenSq
            var scale = 1 + proj
            if abs(scale) < 0.02 { scale = scale < 0 ? -0.02 : 0.02 }
            var next = initial.corners
            if fromCenter {
                let halfA = CGPoint(x: (initial.corners[a].x - initial.corners[oppA].x) * 0.5,
                                    y: (initial.corners[a].y - initial.corners[oppA].y) * 0.5)
                let halfB = CGPoint(x: (initial.corners[b].x - initial.corners[oppB].x) * 0.5,
                                    y: (initial.corners[b].y - initial.corners[oppB].y) * 0.5)
                let midA = CGPoint(x: (initial.corners[a].x + initial.corners[oppA].x) * 0.5,
                                   y: (initial.corners[a].y + initial.corners[oppA].y) * 0.5)
                let midB = CGPoint(x: (initial.corners[b].x + initial.corners[oppB].x) * 0.5,
                                   y: (initial.corners[b].y + initial.corners[oppB].y) * 0.5)
                next[a] = CGPoint(x: midA.x + halfA.x * scale, y: midA.y + halfA.y * scale)
                next[oppA] = CGPoint(x: midA.x - halfA.x * scale, y: midA.y - halfA.y * scale)
                next[b] = CGPoint(x: midB.x + halfB.x * scale, y: midB.y + halfB.y * scale)
                next[oppB] = CGPoint(x: midB.x - halfB.x * scale, y: midB.y - halfB.y * scale)
            } else {
                next[a] = CGPoint(x: initial.corners[oppA].x + (initial.corners[a].x - initial.corners[oppA].x) * scale,
                                  y: initial.corners[oppA].y + (initial.corners[a].y - initial.corners[oppA].y) * scale)
                next[b] = CGPoint(x: initial.corners[oppB].x + (initial.corners[b].x - initial.corners[oppB].x) * scale,
                                  y: initial.corners[oppB].y + (initial.corners[b].y - initial.corners[oppB].y) * scale)
            }
            corners = next
        }
    }

    /// Maps destination canvas point `(x, y, 1)` to normalized source UV `(u*w, v*w, w)` in `[0, 1]^2`.
    func inverseHomographyToUV() -> simd_float3x3? {
        guard let forward = FreeTransformMath.unitSquareToQuad(corners) else { return nil }
        let det = forward.determinant
        guard abs(det) > 1e-12 else { return nil }
        let inv = forward.inverse
        return simd_float3x3(
            SIMD3<Float>(Float(inv.columns.0.x), Float(inv.columns.0.y), Float(inv.columns.0.z)),
            SIMD3<Float>(Float(inv.columns.1.x), Float(inv.columns.1.y), Float(inv.columns.1.z)),
            SIMD3<Float>(Float(inv.columns.2.x), Float(inv.columns.2.y), Float(inv.columns.2.z))
        )
    }
}

nonisolated enum FreeTransformMath {
    /// Computes the 3x3 projective homography mapping unit square
    /// `(0,0)->q[0], (1,0)->q[1], (1,1)->q[2], (0,1)->q[3]`.
    static func unitSquareToQuad(_ q: [CGPoint]) -> simd_double3x3? {
        guard q.count == 4 else { return nil }
        let x0 = Double(q[0].x), y0 = Double(q[0].y)
        let x1 = Double(q[1].x), y1 = Double(q[1].y)
        let x2 = Double(q[2].x), y2 = Double(q[2].y)
        let x3 = Double(q[3].x), y3 = Double(q[3].y)

        let dx1 = x1 - x2, dy1 = y1 - y2
        let dx2 = x3 - x2, dy2 = y3 - y2
        let sx = x0 - x1 + x2 - x3
        let sy = y0 - y1 + y2 - y3

        let denom = dx1 * dy2 - dx2 * dy1
        guard abs(denom) > 1e-12 else { return nil }

        let g = (sx * dy2 - dx2 * sy) / denom
        let h = (dx1 * sy - sx * dy1) / denom
        let a = x1 - x0 + g * x1
        let b = x3 - x0 + h * x3
        let c = x0
        let d = y1 - y0 + g * y1
        let e = y3 - y0 + h * y3
        let f = y0

        return simd_double3x3(
            SIMD3<Double>(a, d, g),
            SIMD3<Double>(b, e, h),
            SIMD3<Double>(c, f, 1)
        )
    }

    static func project(_ m: simd_double3x3, point: CGPoint) -> CGPoint? {
        let v = m * SIMD3<Double>(Double(point.x), Double(point.y), 1)
        guard abs(v.z) > 1e-12 else { return nil }
        return CGPoint(x: v.x / v.z, y: v.y / v.z)
    }
}
