import AgentCUACore
import SwiftUI

extension CaptureTarget {
    var previewLabel: String {
        switch self {
        case .browserTab(let id): "Tab \(id)"
        case .window(let id): "Window \(id)"
        case .display(let id): "Display \(id)"
        }
    }

    var previewNumber: String {
        switch self {
        case .browserTab(let id): "Tab \(id.prefix(5))"
        case .window(let id): "#\(id)"
        case .display(let id): "#\(id)"
        }
    }
}

struct PreviewWindowCard: Identifiable {
    let target: CaptureTarget
    var title: String
    var image: NSImage?
    let frameID: String
    let capturedAt: UInt64
    // Thumbnail decoding rounds to whole pixels. Keep the original dimensions
    // through promotion so a new decoder result cannot reset a running spring.
    var sourceAspect: CGFloat? = nil
    var id: String { target.previewLabel }

    var stale: Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        return now >= capturedAt && now - capturedAt > 2_500_000_000
    }

    var aspect: CGFloat {
        if let sourceAspect, sourceAspect.isFinite, sourceAspect > 0 { return sourceAspect }
        guard let size = image?.size, size.height > 0, size.width > 0 else { return 1.4 }
        return size.width / size.height
    }
}

/// All dimensions are in points. Each card keeps its own aspect, including
/// during a switch between a short landscape and a tall portrait window.
struct PreviewStackLayout: Equatable {
    let frames: [CGRect]
    let size: CGSize
    static let margin: CGFloat = 14
    static let baseWidth: CGFloat = 200
    // At 2× the 400-pixel front card exposes 56 px to the left and 44–45 px above the rear card.
    static let offset = CGSize(width: 28, height: 22)

    init(aspects: [CGFloat], width: CGFloat = baseWidth, overview: Bool = false, corner: PreviewCorner = .topRight) {
        let limit = width.isFinite ? max(1, min(400, width)) : Self.baseWidth
        let ratios = aspects.isEmpty ? [1.4] : Array(aspects.prefix(WindowCapturePool.capacity))
        let sizes = ratios.map { a -> CGSize in
            guard a.isFinite, a > 0 else { return CGSize(width: limit, height: limit) }
            if a >= 1 { return CGSize(width: limit, height: max(1, limit / a)) }
            return CGSize(width: max(1, limit * a), height: limit)
        }
        if overview && sizes.count > 1 {
            let gap: CGFloat = 9
            let columns = sizes.count == 5 ? 3 : 2
            var y: CGFloat = 0
            var positions = [CGRect]()
            for i in stride(from: 0, to: sizes.count, by: columns) {
                let row = sizes[i..<min(i + columns, sizes.count)]
                let height = row.map(\.height).max() ?? 0
                let indent = CGFloat(columns - row.count) * (limit + gap) * 0.5
                for (column, s) in row.enumerated() {
                    let x = indent + CGFloat(column) * (limit + gap) + (limit - s.width) / 2
                    positions.append(CGRect(x: x, y: y + (height - s.height) / 2, width: s.width, height: s.height))
                }
                y += height + gap
            }
            frames = positions
            size = CGSize(width: CGFloat(columns) * (limit + gap) - gap, height: y - gap)
        } else {
            let reach = (sizes.map(\.width).max() ?? limit) + CGFloat(sizes.count - 1) * Self.offset.width
            let height = (sizes.map(\.height).max() ?? 0) + CGFloat(sizes.count - 1) * Self.offset.height
            let positions = sizes.enumerated().map { i, s in
                let dx = CGFloat(i) * Self.offset.width, dy = CGFloat(i) * Self.offset.height
                return CGRect(x: corner.left ? dx : reach - s.width - dx,
                              y: corner.top ? dy : height - s.height - dy,
                              width: s.width, height: s.height)
            }
            frames = positions
            // A switch only changes card positions. Reserve the tallest
            // permutation once so the host never resizes during a shuffle.
            size = CGSize(width: reach, height: height)
        }
    }

    /// A transparent host may be a fraction of a point larger than the
    /// fitted image. The front card always stays anchored at the top right.
    func fitted(in bounds: CGSize) -> [CGRect] {
        guard size.width > 0, size.height > 0 else { return [] }
        let scale = min(max(0, bounds.width) / size.width, max(0, bounds.height) / size.height)
        return frames.map { rect in
            CGRect(x: bounds.width - (size.width - rect.minX) * scale, y: rect.minY * scale,
                   width: rect.width * scale, height: rect.height * scale)
        }
    }
}
