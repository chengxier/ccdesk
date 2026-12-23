import Foundation

enum PIPPlacement {
    static let minimumWidth: CGFloat = 80
    static let collapsedHeight: CGFloat = 36

    static func maximumSize(on visible: CGRect) -> CGSize {
        CGSize(width: min(900, visible.width), height: min(640, visible.height))
    }

    static func constrained(_ frame: CGRect, to visible: CGRect) -> CGRect {
        let maximum = maximumSize(on: visible)
        let width = min(max(frame.width, min(minimumWidth, maximum.width)), maximum.width)
        let height = min(max(frame.height, min(collapsedHeight, maximum.height)), maximum.height)
        let x = min(max(frame.minX, visible.minX), visible.maxX - width)
        let y = min(max(frame.minY, visible.minY), visible.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Keep a foreground pointer path clear of the preview. The enclosing
    /// rectangle also covers the segments between sampled drag positions.
    static func clearing(_ path: [CGPoint], frame: CGRect, in visible: CGRect) -> CGRect? {
        guard !path.isEmpty else { return frame }
        let blocked = path.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: CGSize(width: 1, height: 1))) }
            .insetBy(dx: -10, dy: -10)
        guard frame.intersects(blocked) else { return frame }
        let candidates = [visible.minX + 12, visible.maxX - frame.width - 12].flatMap { x in
            [visible.minY + 12, visible.maxY - frame.height - 12].map { y in
                constrained(CGRect(origin: CGPoint(x: x, y: y), size: frame.size), to: visible)
            }
        }
        return candidates.filter { !$0.intersects(blocked) }.min {
            hypot($0.minX - frame.minX, $0.minY - frame.minY) < hypot($1.minX - frame.minX, $1.minY - frame.minY)
        }
    }

    static func anchoredRect(from current: CGRect, newSize: CGSize, in visible: CGRect) -> CGRect {
        let x = current.midX >= visible.midX ? current.maxX - newSize.width : current.minX
        let y = current.midY >= visible.midY ? current.maxY - newSize.height : current.minY
        return constrained(CGRect(x: x, y: y, width: newSize.width, height: newSize.height), to: visible)
    }

    static func aspectLockedSize(from current: CGSize, proposed: CGSize, aspectRatio: CGFloat,
                                 in visible: CGRect) -> CGSize {
        guard aspectRatio.isFinite, aspectRatio > 0 else {
            return constrained(CGRect(origin: visible.origin, size: proposed), to: visible).size
        }
        let maximum = maximumSize(on: visible)
        let widthDriven = abs(proposed.width - current.width) >= abs(proposed.height - current.height)
        let wanted = widthDriven ? proposed.width : proposed.height * aspectRatio
        let w = min(max(wanted, minimumWidth, collapsedHeight * aspectRatio), maximum.width, maximum.height * aspectRatio)
        return CGSize(width: w.rounded(), height: (w / aspectRatio).rounded())
    }
}
