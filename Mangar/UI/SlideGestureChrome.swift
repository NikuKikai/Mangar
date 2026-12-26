import SwiftUI
import UIKit

private struct DockEdgeEnvironmentKey: EnvironmentKey {
    static let defaultValue: DockEdge? = nil
}

extension EnvironmentValues {
    /// The workspace edge the enclosing dock panel is currently docked to (`nil` when floating).
    var dockEdge: DockEdge? {
        get { self[DockEdgeEnvironmentKey.self] }
        set { self[DockEdgeEnvironmentKey.self] = newValue }
    }
}

/// Direction a slide-out or slide-trigger control expands toward.
enum SlideDirection: Equatable {
    case leading, trailing, top, bottom

    func indicatorFrame(in bounds: CGRect) -> CGRect {
        switch self {
        case .leading:  CGRect(x: bounds.minX + 2, y: (bounds.height - 7) / 2, width: 1, height: 7)
        case .trailing: CGRect(x: bounds.maxX - 3, y: (bounds.height - 7) / 2, width: 1, height: 7)
        case .top:      CGRect(x: (bounds.width - 7) / 2, y: bounds.minY + 2, width: 7, height: 1)
        case .bottom:   CGRect(x: (bounds.width - 7) / 2, y: bounds.maxY - 3, width: 7, height: 1)
        }
    }

    var iconOffset: CGSize {
        switch self {
        case .leading:  CGSize(width: 1, height: 0)
        case .trailing: CGSize(width: -1, height: 0)
        case .top:      CGSize(width: 0, height: 1)
        case .bottom:   CGSize(width: 0, height: -1)
        }
    }

    func isTriggered(_ point: CGPoint, in bounds: CGRect, threshold: CGFloat = 4) -> Bool {
        switch self {
        case .leading:  point.x < bounds.minX - threshold
        case .trailing: point.x > bounds.maxX + threshold
        case .top:      point.y < bounds.minY - threshold
        case .bottom:   point.y > bounds.maxY + threshold
        }
    }

    func popupFrame(anchor: CGRect, size: CGSize, safe: CGRect, currentRowOffset: CGFloat) -> CGRect {
        let x: CGFloat
        let y: CGFloat
        switch self {
        case .trailing:
            x = max(safe.minX, min(anchor.maxX + 4, safe.maxX - size.width))
            y = max(safe.minY, min(anchor.midY - 18 - currentRowOffset, safe.maxY - size.height))
        case .leading:
            x = max(safe.minX, min(anchor.minX - 4 - size.width, safe.maxX - size.width))
            y = max(safe.minY, min(anchor.midY - 18 - currentRowOffset, safe.maxY - size.height))
        case .bottom:
            x = max(safe.minX, min(anchor.minX, safe.maxX - size.width))
            y = max(safe.minY, min(anchor.maxY + 4, safe.maxY - size.height))
        case .top:
            x = max(safe.minX, min(anchor.minX, safe.maxX - size.width))
            y = max(safe.minY, min(anchor.minY - 4 - size.height, safe.maxY - size.height))
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    static func indicatorColor(active: Bool) -> UIColor {
        active ? .systemBlue : UIColor.white.withAlphaComponent(0.45)
    }
}

/// Determines how a slide control picks its direction based on its panel's dock edge.
enum SlideDirectionPolicy: Equatable {
    /// Expands toward the canvas interior (e.g. left-docked -> right, right-docked -> left).
    case inward(fallback: SlideDirection)
    /// Always expands in a fixed direction regardless of dock edge.
    case fixed(SlideDirection)

    func resolve(for edge: DockEdge?) -> SlideDirection {
        switch self {
        case .fixed(let dir): return dir
        case .inward(let fallback):
            switch edge {
            case .leading:  return .trailing
            case .trailing: return .leading
            case .top:      return .bottom
            case .bottom:   return .top
            case nil:       return fallback
            }
        }
    }
}
