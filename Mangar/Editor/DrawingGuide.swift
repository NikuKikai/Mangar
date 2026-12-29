import Foundation
import CoreGraphics
import simd

nonisolated enum DrawingGuideKind: String, Codable, CaseIterable, Sendable {
    case line
    case ellipse
    case perspectiveGrid
    case perspectiveEdges
    case symmetry

    var icon: String {
        switch self {
        case .line: "line.diagonal"
        case .ellipse: "oval"
        case .perspectiveGrid: "grid"
        case .perspectiveEdges: "cube.transparent"
        case .symmetry: "rectangle.split.2x1"
        }
    }
}

nonisolated struct GuideSegment: Codable, Equatable, Sendable {
    var a: CGPoint
    var b: CGPoint
}

nonisolated struct GuideEdgePair: Codable, Equatable, Sendable {
    var first: GuideSegment
    var second: GuideSegment

    /// Homogeneous 2D intersection of the two segments' supporting lines.
    /// When the lines are parallel, `z == 0` and `(x, y)` is the shared direction.
    var vanishingPoint: SIMD3<Double> {
        let l1 = Self.lineEquation(first.a, first.b)
        let l2 = Self.lineEquation(second.a, second.b)
        let cross = simd_cross(l1, l2)
        if abs(cross.z) > 1e-8 {
            return SIMD3<Double>(cross.x / cross.z, cross.y / cross.z, 1.0)
        }
        let dx = Double(first.b.x - first.a.x), dy = Double(first.b.y - first.a.y)
        let len = hypot(dx, dy)
        guard len > 1e-9 else { return SIMD3<Double>(1, 0, 0) }
        return SIMD3<Double>(dx / len, dy / len, 0.0)
    }

    private static func lineEquation(_ p: CGPoint, _ q: CGPoint) -> SIMD3<Double> {
        let x1 = Double(p.x), y1 = Double(p.y), x2 = Double(q.x), y2 = Double(q.y)
        return SIMD3<Double>(y1 - y2, x2 - x1, x1 * y2 - x2 * y1)
    }
}

nonisolated struct DrawingGuide: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var kind: DrawingGuideKind
    var isEnabled = true
    /// Reference origin in canvas pixels (line anchor, ellipse center, or camera principal point).
    var origin: CGPoint
    /// Rotation angle in radians (line direction, ellipse rotation, or camera roll).
    var angle: Double = 0
    /// Ellipse semi-axes in canvas pixels.
    var radiusX: Double = 240
    var radiusY: Double = 140
    /// 3D camera parameters for `.perspectiveGrid`.
    var yaw: Double = 0.55
    var pitch: Double = 0.28
    /// Equivalent 35mm focal length (18mm wide .. 135mm telephoto).
    var focalLengthMM: Double = 35
    /// World-space ground grid spacing in arbitrary units.
    var gridScale: Double = 1.0
    /// Per-guide canvas dimming opacity (0...0.85) while editing this guide.
    var canvasDimOpacity: Double = 0.42
    /// Which perspective axes participate in snapping: `[X, Y, Z]`.
    var enabledAxes: [Bool] = [true, true, true]
    /// Color index for single-direction guides (`0: red, 1: green, 2: blue`).
    var colorIndex: Int = 0
    /// Control segments for single-direction `.perspectiveEdges` (2 or more segments sharing one fitted VP).
    var guideSegments: [GuideSegment] = []
    /// Legacy field kept for backward compatibility with earlier saves.
    var edgePairs: [GuideEdgePair] = []

    init(id: UUID = UUID(), kind: DrawingGuideKind, isEnabled: Bool = true, origin: CGPoint,
         angle: Double = 0, radiusX: Double = 240, radiusY: Double = 140,
         yaw: Double = 0.55, pitch: Double = 0.28, focalLengthMM: Double = 35,
         gridScale: Double = 1.0, canvasDimOpacity: Double = 0.42,
         enabledAxes: [Bool] = [true, true, true], colorIndex: Int = 0,
         guideSegments: [GuideSegment] = [], edgePairs: [GuideEdgePair] = []) {
        self.id = id; self.kind = kind; self.isEnabled = isEnabled; self.origin = origin
        self.angle = angle; self.radiusX = radiusX; self.radiusY = radiusY
        self.yaw = yaw; self.pitch = pitch; self.focalLengthMM = focalLengthMM
        self.gridScale = gridScale; self.canvasDimOpacity = canvasDimOpacity
        self.enabledAxes = enabledAxes; self.colorIndex = colorIndex
        self.guideSegments = guideSegments; self.edgePairs = edgePairs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decodeIfPresent(DrawingGuideKind.self, forKey: .kind) ?? .line
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        origin = try c.decodeIfPresent(CGPoint.self, forKey: .origin) ?? .zero
        angle = try c.decodeIfPresent(Double.self, forKey: .angle) ?? 0
        radiusX = try c.decodeIfPresent(Double.self, forKey: .radiusX) ?? 240
        radiusY = try c.decodeIfPresent(Double.self, forKey: .radiusY) ?? 140
        yaw = try c.decodeIfPresent(Double.self, forKey: .yaw) ?? 0.55
        pitch = try c.decodeIfPresent(Double.self, forKey: .pitch) ?? 0.28
        focalLengthMM = try c.decodeIfPresent(Double.self, forKey: .focalLengthMM) ?? 35
        gridScale = try c.decodeIfPresent(Double.self, forKey: .gridScale) ?? 1.0
        canvasDimOpacity = try c.decodeIfPresent(Double.self, forKey: .canvasDimOpacity) ?? 0.42
        enabledAxes = try c.decodeIfPresent([Bool].self, forKey: .enabledAxes) ?? [true, true, true]
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex) ?? 0
        guideSegments = try c.decodeIfPresent([GuideSegment].self, forKey: .guideSegments) ?? []
        edgePairs = try c.decodeIfPresent([GuideEdgePair].self, forKey: .edgePairs) ?? []
    }

    static func make(_ kind: DrawingGuideKind, center: CGPoint, canvasSize: CGSize) -> DrawingGuide {
        let span = max(120, min(canvasSize.width, canvasSize.height) * 0.25)
        switch kind {
        case .line:
            return DrawingGuide(kind: .line, origin: center, angle: 0)
        case .ellipse:
            return DrawingGuide(kind: .ellipse, origin: center, angle: 0, radiusX: span, radiusY: span * 0.6)
        case .perspectiveGrid:
            return DrawingGuide(kind: .perspectiveGrid, origin: center, angle: 0, yaw: 0.55, pitch: 0.28, focalLengthMM: 35)
        case .perspectiveEdges:
            let s = span * 0.7
            let segs = [
                GuideSegment(a: CGPoint(x: center.x - s, y: center.y - s * 0.4), b: CGPoint(x: center.x + s * 0.2, y: center.y - s * 0.15)),
                GuideSegment(a: CGPoint(x: center.x - s, y: center.y + s * 0.4), b: CGPoint(x: center.x + s * 0.2, y: center.y + s * 0.15)),
            ]
            return DrawingGuide(kind: .perspectiveEdges, origin: center, guideSegments: segs)
        case .symmetry:
            return DrawingGuide(kind: .symmetry, origin: center, angle: .pi / 2)
        }
    }

    /// Reflects a canvas point across this symmetry guide's axis.
    func mirroredPoint(_ point: CGPoint) -> CGPoint {
        let ux = cos(angle), uy = sin(angle)
        let dx = Double(point.x - origin.x), dy = Double(point.y - origin.y)
        let proj = dx * ux + dy * uy
        let footX = Double(origin.x) + ux * proj
        let footY = Double(origin.y) + uy * proj
        return CGPoint(x: 2 * footX - Double(point.x), y: 2 * footY - Double(point.y))
    }

    /// Reflects a stylus azimuth angle across this symmetry guide's axis.
    func mirroredAzimuth(_ azimuth: Double) -> Double {
        2 * angle - azimuth
    }

    // MARK: - 3D Camera Projection (pure 2D math, no 3D render pipeline)

    /// Focal length in canvas pixels for a given reference span (e.g. canvas width).
    func focalPixels(referenceSpan: Double) -> Double {
        let clamped = min(max(focalLengthMM, 12), 200)
        return referenceSpan * (clamped / 36.0)
    }

    /// World-to-camera 3x3 rotation matrix (yaw around Y, pitch around X, roll around Z).
    var cameraRotation: simd_double3x3 {
        let cy = cos(yaw), sy = sin(yaw)
        let cp = cos(pitch), sp = sin(pitch)
        let cr = cos(angle), sr = sin(angle)
        let rotY = simd_double3x3(SIMD3(cy, 0, -sy), SIMD3(0, 1, 0), SIMD3(sy, 0, cy))
        let rotX = simd_double3x3(SIMD3(1, 0, 0), SIMD3(0, cp, sp), SIMD3(0, -sp, cp))
        let rotZ = simd_double3x3(SIMD3(cr, sr, 0), SIMD3(-sr, cr, 0), SIMD3(0, 0, 1))
        return rotZ * rotX * rotY
    }

    /// Projects a 3D world point (camera at `(0, cameraHeight, 0)`, looking along `+Z`) to 2D canvas coordinates.
    func projectWorld(_ world: SIMD3<Double>, referenceSpan: Double) -> CGPoint? {
        let camPos = SIMD3<Double>(0, 2.0, 0)
        let c = cameraRotation * (world - camPos)
        guard c.z > 0.05 else { return nil }
        let f = focalPixels(referenceSpan: referenceSpan)
        return CGPoint(x: Double(origin.x) + (c.x / c.z) * f,
                       y: Double(origin.y) - (c.y / c.z) * f)
    }

    /// Projects a 3D world direction vector to a homogeneous 2D vanishing point `(x, y, w)`.
    /// When `c.z ≈ 0` (axis parallel to image plane), returns `(dx, dy, 0)` cleanly without infinity.
    func vanishingPoint(forWorldAxis axis: SIMD3<Double>, referenceSpan: Double) -> SIMD3<Double> {
        let c = cameraRotation * axis
        let f = focalPixels(referenceSpan: referenceSpan)
        if abs(c.z) > 1e-5 {
            return SIMD3<Double>(Double(origin.x) + (c.x / c.z) * f,
                                 Double(origin.y) - (c.y / c.z) * f,
                                 1.0)
        }
        let len = hypot(c.x, c.y)
        guard len > 1e-9 else { return SIMD3<Double>(1, 0, 0) }
        return SIMD3<Double>(c.x / len, -c.y / len, 0.0)
    }

    /// Effective segments for `.perspectiveEdges` (falls back to legacy `edgePairs` if present).
    var resolvedEdgeSegments: [GuideSegment] {
        if !guideSegments.isEmpty { return guideSegments }
        return edgePairs.flatMap { [$0.first, $0.second] }
    }

    /// Least-squares best-fit homogeneous vanishing point for all control segments of `.perspectiveEdges`.
    /// - For 2 converging lines, returns their exact intersection `(x, y, 1)`.
    /// - For 3+ lines, minimizes squared perpendicular distance to all supporting lines.
    /// - For parallel lines, returns the average unit direction `(dx, dy, 0)`.
    func fittedVanishingPoint() -> SIMD3<Double>? {
        let segs = resolvedEdgeSegments
        guard segs.count >= 2 else { return nil }
        var a00 = 0.0, a01 = 0.0, a11 = 0.0
        var b0 = 0.0, b1 = 0.0
        var sumDir = SIMD2<Double>(0, 0)
        var refDir: SIMD2<Double>?
        for seg in segs {
            let dx = Double(seg.b.x - seg.a.x), dy = Double(seg.b.y - seg.a.y)
            let len = hypot(dx, dy)
            guard len > 1e-6 else { continue }
            var dir = SIMD2<Double>(dx / len, dy / len)
            if let ref = refDir, simd_dot(dir, ref) < 0 { dir = -dir }
            if refDir == nil { refDir = dir }
            sumDir += dir
            let nx = -dir.y, ny = dir.x
            let d = nx * Double(seg.a.x) + ny * Double(seg.a.y)
            a00 += nx * nx
            a01 += nx * ny
            a11 += ny * ny
            b0 += d * nx
            b1 += d * ny
        }
        let det = a00 * a11 - a01 * a01
        if abs(det) > 1e-4 {
            let x = (a11 * b0 - a01 * b1) / det
            let y = (a00 * b1 - a01 * b0) / det
            if x.isFinite && y.isFinite { return SIMD3<Double>(x, y, 1.0) }
        }
        let dlen = hypot(sumDir.x, sumDir.y)
        guard dlen > 1e-6 else { return nil }
        return SIMD3<Double>(sumDir.x / dlen, sumDir.y / dlen, 0.0)
    }

    /// All active homogeneous vanishing points for perspective snapping.
    func vanishingPoints(referenceSpan: Double) -> [SIMD3<Double>] {
        let active = { (i: Int) -> Bool in i < enabledAxes.count ? enabledAxes[i] : true }
        switch kind {
        case .perspectiveGrid:
            var vps: [SIMD3<Double>] = []
            if active(0) { vps.append(vanishingPoint(forWorldAxis: SIMD3(1, 0, 0), referenceSpan: referenceSpan)) }
            if active(1) { vps.append(vanishingPoint(forWorldAxis: SIMD3(0, 1, 0), referenceSpan: referenceSpan)) }
            if active(2) { vps.append(vanishingPoint(forWorldAxis: SIMD3(0, 0, 1), referenceSpan: referenceSpan)) }
            return vps
        case .perspectiveEdges:
            return fittedVanishingPoint().map { [$0] } ?? []
        case .line, .ellipse, .symmetry:
            return []
        }
    }

    /// Projects a 3D world-space segment to 2D canvas coordinates with exact near-plane clipping (`z >= 0.1`).
    /// The 3D world origin `(0, 0, 0)` always projects exactly onto `guide.origin` in canvas space.
    func projectClippedSegment(from a: SIMD3<Double>, to b: SIMD3<Double>, referenceSpan: Double) -> (CGPoint, CGPoint)? {
        let orbitDistance = 6.0
        let r = cameraRotation
        var ca = r * a + SIMD3<Double>(0, 0, orbitDistance)
        var cb = r * b + SIMD3<Double>(0, 0, orbitDistance)
        let nearZ = 0.1
        if ca.z < nearZ && cb.z < nearZ { return nil }
        if ca.z < nearZ {
            let t = (nearZ - ca.z) / (cb.z - ca.z)
            ca = ca + (cb - ca) * t
        } else if cb.z < nearZ {
            let t = (nearZ - cb.z) / (ca.z - cb.z)
            cb = cb + (ca - cb) * t
        }
        let f = focalPixels(referenceSpan: referenceSpan)
        let pa = CGPoint(x: Double(origin.x) + (ca.x / ca.z) * f, y: Double(origin.y) - (ca.y / ca.z) * f)
        let pb = CGPoint(x: Double(origin.x) + (cb.x / cb.z) * f, y: Double(origin.y) - (cb.y / cb.z) * f)
        return (pa, pb)
    }

    /// Intersects a 2D canvas-space ray with a 3D coordinate plane (`0: y=0`, `1: z=0`, `2: x=0`).
    private func intersectPlane(_ plane: Int, canvasPoint: CGPoint, referenceSpan: Double) -> SIMD3<Double>? {
        let f = focalPixels(referenceSpan: referenceSpan)
        let dirCam = SIMD3<Double>((Double(canvasPoint.x) - Double(origin.x)) / f,
                                   -(Double(canvasPoint.y) - Double(origin.y)) / f,
                                   1.0)
        let rInv = cameraRotation.transpose
        let camWorld = rInv * SIMD3<Double>(0, 0, -6.0)
        let dirWorld = rInv * dirCam
        let num: Double, den: Double
        switch plane {
        case 0: num = -camWorld.y; den = dirWorld.y
        case 1: num = -camWorld.z; den = dirWorld.z
        default: num = -camWorld.x; den = dirWorld.x
        }
        guard abs(den) > 1e-5 else { return nil }
        let t = num / den
        guard t > 0.05 && t < 500.0 else { return nil }
        return camWorld + dirWorld * t
    }

    /// Computes 2D grid segments across all 3 orthogonal planes, grouped by the 3D axis
    /// each line is parallel to (`x`: red, `y`: green, `z`: blue).
    /// Lines that never intersect `canvasFilterBounds` are not generated at all; lines
    /// that do intersect the canvas are emitted in full (extending to their vanishing points).
    func axisGroupedGridSegments(referenceSpan: Double,
                                 visibleBounds: CGRect? = nil,
                                 canvasFilterBounds: CGRect? = nil,
                                 maxLinesPerAxis: Int = 20) -> (x: [(CGPoint, CGPoint)], y: [(CGPoint, CGPoint)], z: [(CGPoint, CGPoint)]) {
        guard kind == .perspectiveGrid else { return ([], [], []) }
        var xLines: [(CGPoint, CGPoint)] = []
        var yLines: [(CGPoint, CGPoint)] = []
        var zLines: [(CGPoint, CGPoint)] = []
        let baseStep = max(0.25, gridScale)
        let longExtent = 100_000.0
        let sampleBounds = canvasFilterBounds ?? visibleBounds

        func intersectsCanvas(_ seg: (CGPoint, CGPoint)) -> Bool {
            guard let rect = canvasFilterBounds, !rect.isNull, !rect.isEmpty else { return true }
            return CanvasViewportGeometry.clipSegment(seg.0, seg.1, to: rect) != nil
        }

        for plane in 0..<3 {
            var minU = -6.0, maxU = 6.0, minV = -6.0, maxV = 6.0
            if let bounds = sampleBounds, !bounds.isNull, !bounds.isEmpty {
                let samplePts = [
                    CGPoint(x: bounds.minX, y: bounds.minY),
                    CGPoint(x: bounds.maxX, y: bounds.minY),
                    CGPoint(x: bounds.maxX, y: bounds.maxY),
                    CGPoint(x: bounds.minX, y: bounds.maxY),
                    CGPoint(x: bounds.midX, y: bounds.midY),
                    CGPoint(x: bounds.midX, y: bounds.minY),
                    CGPoint(x: bounds.midX, y: bounds.maxY),
                    CGPoint(x: bounds.minX, y: bounds.midY),
                    CGPoint(x: bounds.maxX, y: bounds.midY),
                ]
                var us: [Double] = [], vs: [Double] = []
                for pt in samplePts {
                    if let hit = intersectPlane(plane, canvasPoint: pt, referenceSpan: referenceSpan) {
                        let u: Double, v: Double
                        switch plane {
                        case 0: u = hit.x; v = hit.z
                        case 1: u = hit.x; v = hit.y
                        default: u = hit.y; v = hit.z
                        }
                        if u.isFinite && v.isFinite && abs(u) < 400 && abs(v) < 400 {
                            us.append(u); vs.append(v)
                        }
                    }
                }
                if let u0 = us.min(), let u1 = us.max(), let v0 = vs.min(), let v1 = vs.max() {
                    minU = u0; maxU = u1
                    minV = v0; maxV = v1
                }
            }
            let spanU = max(maxU - minU, baseStep)
            let spanV = max(maxV - minV, baseStep)
            let stepU = baseStep * Double(max(1, Int(ceil((spanU / baseStep) / Double(maxLinesPerAxis)))))
            let stepV = baseStep * Double(max(1, Int(ceil((spanV / baseStep) / Double(maxLinesPerAxis)))))
            let iU0 = Int(floor(minU / stepU)), iU1 = Int(ceil(maxU / stepU))
            let iV0 = Int(floor(minV / stepV)), iV1 = Int(ceil(maxV / stepV))

            if iU0 <= iU1 {
                for i in iU0...iU1 where i != 0 {
                    let u = Double(i) * stepU
                    switch plane {
                    case 0:
                        if let s = projectClippedSegment(from: SIMD3(u, 0, -longExtent), to: SIMD3(u, 0, longExtent), referenceSpan: referenceSpan), intersectsCanvas(s) { zLines.append(s) }
                    case 1:
                        if let s = projectClippedSegment(from: SIMD3(u, -longExtent, 0), to: SIMD3(u, longExtent, 0), referenceSpan: referenceSpan), intersectsCanvas(s) { yLines.append(s) }
                    default:
                        if let s = projectClippedSegment(from: SIMD3(0, u, -longExtent), to: SIMD3(0, u, longExtent), referenceSpan: referenceSpan), intersectsCanvas(s) { zLines.append(s) }
                    }
                }
            }
            if iV0 <= iV1 {
                for i in iV0...iV1 where i != 0 {
                    let v = Double(i) * stepV
                    switch plane {
                    case 0:
                        if let s = projectClippedSegment(from: SIMD3(-longExtent, 0, v), to: SIMD3(longExtent, 0, v), referenceSpan: referenceSpan), intersectsCanvas(s) { xLines.append(s) }
                    case 1:
                        if let s = projectClippedSegment(from: SIMD3(-longExtent, v, 0), to: SIMD3(longExtent, v, 0), referenceSpan: referenceSpan), intersectsCanvas(s) { xLines.append(s) }
                    default:
                        if let s = projectClippedSegment(from: SIMD3(0, -longExtent, v), to: SIMD3(0, longExtent, v), referenceSpan: referenceSpan), intersectsCanvas(s) { yLines.append(s) }
                    }
                }
            }
        }
        return (xLines, yLines, zLines)
    }

    /// Legacy alias used by tests.
    func groundGridSegments(referenceSpan: Double, halfCount: Int = 8) -> [(CGPoint, CGPoint)] {
        let grouped = axisGroupedGridSegments(referenceSpan: referenceSpan)
        return grouped.x + grouped.z
    }

    /// The 3D coordinate axes (X, Y, Z) passing through `(0, 0, 0)` extending to their exact vanishing points.
    func axisSegments(referenceSpan: Double, extent: Double = 100_000.0) -> (x: (CGPoint, CGPoint)?, y: (CGPoint, CGPoint)?, z: (CGPoint, CGPoint)?) {
        let sx = projectClippedSegment(from: SIMD3(-extent, 0, 0), to: SIMD3(extent, 0, 0), referenceSpan: referenceSpan)
        let sy = projectClippedSegment(from: SIMD3(0, -extent, 0), to: SIMD3(0, extent, 0), referenceSpan: referenceSpan)
        let sz = projectClippedSegment(from: SIMD3(0, 0, -extent), to: SIMD3(0, 0, extent), referenceSpan: referenceSpan)
        return (sx, sy, sz)
    }

    /// Horizon anchor point and unit direction vector in canvas coordinates.
    func horizonGeometry(referenceSpan: Double) -> (point: CGPoint, dir: CGPoint)? {
        guard kind == .perspectiveGrid else { return nil }
        let vpX = vanishingPoint(forWorldAxis: SIMD3(1, 0, 0), referenceSpan: referenceSpan)
        let vpZ = vanishingPoint(forWorldAxis: SIMD3(0, 0, 1), referenceSpan: referenceSpan)
        let dir = CGPoint(x: cos(angle), y: sin(angle))
        let anchor: CGPoint
        if vpX.z != 0 && vpZ.z != 0 {
            let p1 = CGPoint(x: vpX.x, y: vpX.y)
            let dx = vpZ.x - vpX.x, dy = vpZ.y - vpX.y
            let len = hypot(dx, dy)
            guard len > 1e-6 else { return nil }
            let d = CGPoint(x: dx / len, y: dy / len)
            // Project `origin` onto the horizon line so the handle stays centered near the viewport.
            let proj = (origin.x - p1.x) * d.x + (origin.y - p1.y) * d.y
            return (CGPoint(x: p1.x + d.x * proj, y: p1.y + d.y * proj), d)
        } else if vpX.z != 0 {
            anchor = CGPoint(x: vpX.x, y: vpX.y)
        } else if vpZ.z != 0 {
            anchor = CGPoint(x: vpZ.x, y: vpZ.y)
        } else {
            return nil
        }
        let proj = (origin.x - anchor.x) * dir.x + (origin.y - anchor.y) * dir.y
        return (CGPoint(x: anchor.x + dir.x * proj, y: anchor.y + dir.y * proj), dir)
    }

    /// Horizon line (two points in canvas space) for `.perspectiveGrid`.
    func horizonLine(referenceSpan: Double) -> (CGPoint, CGPoint)? {
        guard let (p0, dir) = horizonGeometry(referenceSpan: referenceSpan) else { return nil }
        let far = referenceSpan * 4
        return (CGPoint(x: p0.x - dir.x * far, y: p0.y - dir.y * far),
                CGPoint(x: p0.x + dir.x * far, y: p0.y + dir.y * far))
    }
}

// MARK: - Per-Stroke Geometry Snapper

nonisolated struct DrawingGuideSnapper: Sendable {
    private enum ActiveLock: Sendable {
        case none
        case line(origin: CGPoint, dir: CGPoint)
        case ellipse(center: CGPoint, rx: Double, ry: Double, angle: Double)
        case pendingPerspective(start: CGPoint, vps: [SIMD3<Double>], threshold: Double)
    }

    private var lock: ActiveLock = .none

    mutating func reset() { lock = .none }

    mutating func begin(at start: CGPoint, guides: [DrawingGuide], referenceSpan: Double, lockThreshold: Double = 6.0) {
        let enabled = guides.filter(\.isEnabled)
        guard let primary = enabled.last else {
            lock = .none
            return
        }
        // If one or more perspective guides are enabled, combine all their vanishing points.
        let perspectiveVPs = enabled.flatMap { $0.vanishingPoints(referenceSpan: referenceSpan) }
        if !perspectiveVPs.isEmpty && (primary.kind == .perspectiveEdges || primary.kind == .perspectiveGrid) {
            let rayDirs: [SIMD2<Double>] = perspectiveVPs.compactMap { vp in
                if vp.z != 0 {
                    let rx = vp.x - Double(start.x), ry = vp.y - Double(start.y)
                    let rlen = hypot(rx, ry)
                    return rlen > 1e-6 ? SIMD2(rx / rlen, ry / rlen) : nil
                }
                return SIMD2(vp.x, vp.y)
            }
            var minAngle = Double.pi * 0.5
            for i in 0..<rayDirs.count {
                for j in (i + 1)..<rayDirs.count {
                    let d = min(1.0, abs(simd_dot(rayDirs[i], rayDirs[j])))
                    minAngle = min(minAngle, acos(d))
                }
            }
            let factor = minAngle < 0.35 ? (1.0 + (0.35 - minAngle) / 0.35 * 1.5) : 1.0
            lock = .pendingPerspective(start: start, vps: perspectiveVPs, threshold: lockThreshold * factor)
            return
        }
        switch primary.kind {
        case .line:
            lock = .line(origin: start, dir: CGPoint(x: cos(primary.angle), y: sin(primary.angle)))
        case .ellipse:
            let dx = Double(start.x - primary.origin.x)
            let dy = Double(start.y - primary.origin.y)
            let c = cos(-primary.angle), s = sin(-primary.angle)
            let lx = dx * c - dy * s
            let ly = dx * s + dy * c
            let ratio = max(0.05, primary.radiusY / max(primary.radiusX, 1))
            let scale = hypot(lx, ly / ratio)
            let rx = max(1, scale)
            let ry = max(1, scale * ratio)
            lock = .ellipse(center: primary.origin, rx: rx, ry: ry, angle: primary.angle)
        case .perspectiveGrid, .perspectiveEdges, .symmetry:
            lock = .none
        }
    }

    /// Returns `nil` while waiting for perspective direction lock so duplicate start points
    /// are never stacked into an ink blob.
    mutating func snap(_ point: CGPoint) -> CGPoint? {
        switch lock {
        case .none:
            return point
        case .line(let origin, let dir):
            let dx = point.x - origin.x, dy = point.y - origin.y
            let proj = dx * dir.x + dy * dir.y
            return CGPoint(x: origin.x + dir.x * proj, y: origin.y + dir.y * proj)
        case .ellipse(let center, let rx, let ry, let angle):
            let dx = Double(point.x - center.x), dy = Double(point.y - center.y)
            let c = cos(-angle), s = sin(-angle)
            let lx = dx * c - dy * s
            let ly = dx * s + dy * c
            let theta = atan2(ly / ry, lx / rx)
            let ex = rx * cos(theta), ey = ry * sin(theta)
            let rc = cos(angle), rs = sin(angle)
            return CGPoint(x: Double(center.x) + ex * rc - ey * rs,
                           y: Double(center.y) + ex * rs + ey * rc)
        case .pendingPerspective(let start, let vps, let threshold):
            let dx = Double(point.x - start.x), dy = Double(point.y - start.y)
            let dist = hypot(dx, dy)
            guard dist >= threshold else { return nil }
            let moveDir = SIMD2<Double>(dx / dist, dy / dist)
            var bestDir = moveDir
            var bestAlignment = -1.0
            for vp in vps {
                let rayDir: SIMD2<Double>
                if vp.z != 0 {
                    let rx = vp.x - Double(start.x), ry = vp.y - Double(start.y)
                    let rlen = hypot(rx, ry)
                    guard rlen > 1e-6 else { continue }
                    rayDir = SIMD2(rx / rlen, ry / rlen)
                } else {
                    rayDir = SIMD2(vp.x, vp.y)
                }
                let alignment = abs(simd_dot(moveDir, rayDir))
                if alignment > bestAlignment {
                    bestAlignment = alignment
                    bestDir = rayDir
                }
            }
            lock = .line(origin: start, dir: CGPoint(x: bestDir.x, y: bestDir.y))
            let proj = dx * bestDir.x + dy * bestDir.y
            return CGPoint(x: Double(start.x) + bestDir.x * proj, y: Double(start.y) + bestDir.y * proj)
        }
    }
}
