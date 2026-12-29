import Foundation
import CoreGraphics
import simd

enum DrawingGuideChecks {
    static func run() {
        let center = CGPoint(x: 1000, y: 1000)
        let canvasSize = CGSize(width: 2000, height: 2000)

        // 1. Line snapping
        var snapper = DrawingGuideSnapper()
        let line = DrawingGuide(kind: .line, origin: center, angle: 0)
        snapper.begin(at: CGPoint(x: 200, y: 300), guides: [line], referenceSpan: 2000)
        let pLine = snapper.snap(CGPoint(x: 350, y: 420))!
        precondition(abs(pLine.x - 350) < 1e-4 && abs(pLine.y - 300) < 1e-4)

        // 2. Concentric ellipse snapping
        let ellipse = DrawingGuide(kind: .ellipse, origin: center, angle: 0, radiusX: 200, radiusY: 100)
        snapper.begin(at: CGPoint(x: 1100, y: 1000), guides: [ellipse], referenceSpan: 2000)
        let pEllipse = snapper.snap(CGPoint(x: 1000, y: 1200))!
        precondition(abs(pEllipse.x - 1000) < 1e-3 && abs(pEllipse.y - 1050) < 1e-3)

        // 3. 3D camera perspective grid vanishing points & snapping
        let grid = DrawingGuide.make(.perspectiveGrid, center: center, canvasSize: canvasSize)
        let vps = grid.vanishingPoints(referenceSpan: 2000)
        precondition(vps.count == 3)
        let segments = grid.groundGridSegments(referenceSpan: 2000, halfCount: 4)
        precondition(!segments.isEmpty)
        precondition(grid.horizonLine(referenceSpan: 2000) != nil)

        // 4. Perspective edge pairs (parallel lines produce w == 0 without NaN)
        let parallelPair = GuideEdgePair(
            first: GuideSegment(a: CGPoint(x: 0, y: 0), b: CGPoint(x: 0, y: 100)),
            second: GuideSegment(a: CGPoint(x: 50, y: 0), b: CGPoint(x: 50, y: 100))
        )
        let vpInf = parallelPair.vanishingPoint
        precondition(vpInf.z == 0 && abs(vpInf.y) > 0.99)

        let convergingPair = GuideEdgePair(
            first: GuideSegment(a: CGPoint(x: 0, y: 0), b: CGPoint(x: 100, y: 100)),
            second: GuideSegment(a: CGPoint(x: 200, y: 0), b: CGPoint(x: 100, y: 100))
        )
        let vpConv = convergingPair.vanishingPoint
        precondition(vpConv.z == 1 && abs(vpConv.x - 100) < 1e-4 && abs(vpConv.y - 100) < 1e-4)

        // 5. N=2 Symmetry guide reflection
        let symV = DrawingGuide(kind: .symmetry, origin: CGPoint(x: 500, y: 500), angle: .pi / 2)
        let mV = symV.mirroredPoint(CGPoint(x: 300, y: 200))
        precondition(abs(mV.x - 700) < 1e-4 && abs(mV.y - 200) < 1e-4)
        let symH = DrawingGuide(kind: .symmetry, origin: CGPoint(x: 500, y: 500), angle: 0)
        let mH = symH.mirroredPoint(CGPoint(x: 300, y: 200))
        precondition(abs(mH.x - 300) < 1e-4 && abs(mH.y - 800) < 1e-4)

        print("PASS DrawingGuide line, ellipse, 3D camera grid, edge-pair and N=2 symmetry")
    }
}
