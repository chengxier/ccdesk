import Foundation

/// AppKit locations use the bottom-left origin. The visible content, not the
/// transparent space around the stack, sits 24 points from each screen edge.
enum PreviewCorner: Int, CaseIterable {
    case topLeft, topRight, bottomRight, bottomLeft
    var left: Bool { self == .bottomLeft || self == .topLeft }
    var top: Bool { self == .topLeft || self == .topRight }

    func origin(size: CGSize, visible: CGRect) -> CGPoint {
        let edge = 24 - PreviewStackLayout.margin
        let x = left ? visible.minX + edge : visible.maxX - size.width - edge
        let y = top ? visible.maxY - size.height - edge : visible.minY + edge
        return PIPPlacement.constrained(CGRect(origin: CGPoint(x: x, y: y), size: size), to: visible).origin
    }

    static func nearest(frame: CGRect, visible: CGRect, velocity: CGPoint) -> PreviewCorner {
        let u = CGPoint(x: velocity.x * 0.55, y: -velocity.y * 0.55)
        let speed = hypot(u.x, u.y)
        let time = min(0.45, max(0.18, 0.18 + speed / 5000))
        let aim = CGPoint(x: frame.minX + u.x * time, y: frame.minY + u.y * time)
        func score(_ corner: PreviewCorner) -> CGFloat {
            let end = corner.origin(size: frame.size, visible: visible)
            let d = CGPoint(x: end.x - frame.minX, y: end.y - frame.minY)
            let approach = max(0, (u.x * d.x + u.y * d.y) / max(0.001, hypot(d.x, d.y)))
            return hypot(aim.x - end.x, aim.y - end.y) - 0.12 * approach
        }
        return allCases.min { score($0) < score($1) } ?? .topRight
    }

    // Interpolate in floating point and round only when an origin is presented.
    static func travel(from: CGPoint, control: CGPoint, to: CGPoint, progress: CGFloat) -> CGPoint {
        let t = max(0, min(1, progress))
        let u = t * t * (3 - 2 * t), v = 1 - u
        return CGPoint(x: v * v * from.x + 2 * v * u * control.x + u * u * to.x,
                       y: v * v * from.y + 2 * v * u * control.y + u * u * to.y)
    }
}
