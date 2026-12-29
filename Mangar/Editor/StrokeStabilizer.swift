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
}
