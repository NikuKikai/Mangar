import Foundation
import CoreGraphics
import simd

enum FreeTransformChecks {
    static func run() {
        let bounds = CGRect(x: 100, y: 200, width: 300, height: 150)
        var state = FreeTransformState(layerID: UUID(), target: .content, sourceBounds: bounds)
        precondition(state.isIdentity)

        // Translate
        let initial = state
        state.applyDrag(handle: .body, from: CGPoint(x: 200, y: 250), to: CGPoint(x: 240, y: 220), initial: initial)
        precondition(!state.isIdentity)
        precondition(abs(state.corners[0].x - 140) < 1e-4 && abs(state.corners[0].y - 170) < 1e-4)

        // Rotate 90 degrees around center
        state.reset()
        precondition(state.isIdentity)
        state.rotate(by: .pi / 2)
        let inv = state.inverseHomographyToUV()!
        // Top-left corner maps back to UV (0, 0), bottom-right to (1, 1)
        let uv0 = project(inv, state.corners[0])
        let uv2 = project(inv, state.corners[2])
        precondition(hypot(uv0.x, uv0.y) < 1e-3)
        precondition(hypot(uv2.x - 1, uv2.y - 1) < 1e-3)

        // Horizontal flip
        state.reset()
        state.flipHorizontal()
        let flipInv = state.inverseHomographyToUV()!
        let leftUV = project(flipInv, CGPoint(x: bounds.minX, y: bounds.minY))
        precondition(abs(leftUV.x - 1) < 1e-3 && abs(leftUV.y) < 1e-3)

        // Perspective 4-corner homography
        state.reset()
        state.mode = .perspective
        let pInit = state
        state.applyDrag(handle: .corner(1), from: state.corners[1],
                        to: CGPoint(x: state.corners[1].x + 50, y: state.corners[1].y - 30), initial: pInit)
        let perspInv = state.inverseHomographyToUV()!
        let expectedUVs = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
        for i in 0..<4 {
            let uv = project(perspInv, state.corners[i])
            precondition(hypot(uv.x - expectedUVs[i].x, uv.y - expectedUVs[i].y) < 1e-3)
        }

        // Option: center-symmetric scale keeps center fixed
        state.reset()
        state.mode = .proportional
        let cInit = state
        let origCenter = cInit.center
        state.applyDrag(handle: .corner(2), from: cInit.corners[2],
                        to: CGPoint(x: cInit.corners[2].x + 60, y: cInit.corners[2].y + 30),
                        initial: cInit, fromCenter: true)
        precondition(hypot(state.center.x - origCenter.x, state.center.y - origCenter.y) < 1e-3)

        // Command: temporary perspective while in proportional mode moves only one corner
        state.reset()
        let cmdInit = state
        state.applyDrag(handle: .corner(0), from: cmdInit.corners[0],
                        to: CGPoint(x: cmdInit.corners[0].x - 20, y: cmdInit.corners[0].y + 15),
                        initial: cmdInit, temporaryPerspective: true)
        precondition(hypot(state.corners[0].x - (cmdInit.corners[0].x - 20), state.corners[0].y - (cmdInit.corners[0].y + 15)) < 1e-3)
        precondition(hypot(state.corners[1].x - cmdInit.corners[1].x, state.corners[1].y - cmdInit.corners[1].y) < 1e-3)

        // Shift on body drag constrains to 45° axes
        state.reset()
        let shiftInit = state
        state.applyDrag(handle: .body, from: CGPoint(x: 200, y: 250), to: CGPoint(x: 300, y: 260),
                        initial: shiftInit, preserveAspect: true)
        precondition(abs(state.corners[0].y - shiftInit.corners[0].y) < 1e-3)
        print("PASS FreeTransform affine, rotation, flip, perspective and modifier keys")
    }

    private static func project(_ m: simd_float3x3, _ p: CGPoint) -> CGPoint {
        let v = m * SIMD3<Float>(Float(p.x), Float(p.y), 1)
        return CGPoint(x: CGFloat(v.x / v.z), y: CGFloat(v.y / v.z))
    }
}
