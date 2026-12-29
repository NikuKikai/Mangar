import Foundation
import CoreGraphics

/// Real-time stroke stabilizer using exponential smoothing with end-of-stroke catch-up.
/// - `amount == 0`: pass-through with zero latency.
/// - `amount in (0, 1]`: smooths hand jitter while catching up smoothly on pen lift.
nonisolated struct StrokeStabilizer: Sendable {
    private var amount: Double = 0
    private var smoothed: CGPoint?

    mutating func reset() {
        amount = 0
        smoothed = nil
    }

    mutating func begin(at point: CGPoint, amount: Double) {
        self.amount = min(max(amount, 0), 1)
        self.smoothed = point
    }

    mutating func filter(_ point: CGPoint) -> CGPoint {
        guard amount > 0.001, let prev = smoothed else {
            smoothed = point
            return point
        }
        // Higher amount -> smaller alpha -> stronger smoothing.
        let alpha = 1.0 - min(0.92, amount * 0.92)
        let next = CGPoint(
            x: prev.x + (point.x - prev.x) * CGFloat(alpha),
            y: prev.y + (point.y - prev.y) * CGFloat(alpha)
        )
        smoothed = next
        return next
    }

    /// Generates smooth catch-up points from the lagged smoothed position to the final touch point.
    mutating func catchUpPoints(to target: CGPoint) -> [CGPoint] {
        guard amount > 0.001, let prev = smoothed else { return [] }
        let dist = hypot(target.x - prev.x, target.y - prev.y)
        guard dist > 0.5 else { return [] }
        let steps = min(4, max(1, Int(ceil(dist / 6.0))))
        var points: [CGPoint] = []
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            points.append(CGPoint(x: prev.x + (target.x - prev.x) * t,
                                  y: prev.y + (target.y - prev.y) * t))
        }
        smoothed = target
        return points
    }

    /// Post-processing Laplacian smoothing on completed stroke samples.
    /// Pins endpoints to preserve start/end accuracy while smoothing interior jitter.
    static func postSmooth(_ samples: [StrokeSample], amount: Double) -> [StrokeSample] {
        let clamped = min(max(amount, 0), 1)
        guard clamped > 0.001, samples.count >= 3 else { return samples }
        let passes = max(1, Int(round(clamped * 6.0)))
        let weight = 0.25 + 0.35 * clamped
        var current = samples
        var next = samples
        for _ in 0..<passes {
            for i in 1..<(current.count - 1) {
                let prev = current[i - 1]
                let mid = current[i]
                let succ = current[i + 1]
                let avgX = 0.5 * (prev.x + succ.x)
                let avgY = 0.5 * (prev.y + succ.y)
                next[i] = StrokeSample(
                    x: mid.x + (avgX - mid.x) * weight,
                    y: mid.y + (avgY - mid.y) * weight,
                    pressure: mid.pressure,
                    time: mid.time,
                    altitude: mid.altitude,
                    azimuth: mid.azimuth
                )
            }
            swap(&current, &next)
        }
        return current
    }

    /// Applies start/end stroke taper by modulating sample pressure along normalized arc length.
    static func applyTaper(_ samples: [StrokeSample], start: Double, end: Double, minSize: Double) -> [StrokeSample] {
        let sLen = min(max(start, 0), 1)
        let eLen = min(max(end, 0), 1)
        let floorVal = min(max(minSize, 0), 1)
        guard (sLen > 0.001 || eLen > 0.001), samples.count >= 2 else { return samples }
        var dists = [Double](repeating: 0, count: samples.count)
        for i in 1..<samples.count {
            dists[i] = dists[i - 1] + hypot(samples[i].x - samples[i - 1].x, samples[i].y - samples[i - 1].y)
        }
        let total = dists.last ?? 0
        guard total > 0.001 else { return samples }
        var result = samples
        for i in 0..<samples.count {
            let u = dists[i] / total
            var factor = 1.0
            if sLen > 0.001 && u < sLen {
                let t = u / sLen
                factor = min(factor, floorVal + (1.0 - floorVal) * t)
            }
            if eLen > 0.001 && (1.0 - u) < eLen {
                let t = (1.0 - u) / eLen
                factor = min(factor, floorVal + (1.0 - floorVal) * t)
            }
            let s = samples[i]
            result[i] = StrokeSample(x: s.x, y: s.y, pressure: s.pressure * factor,
                                     time: s.time, altitude: s.altitude, azimuth: s.azimuth)
        }
        return result
    }
}
