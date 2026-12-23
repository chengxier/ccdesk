import AgentCUACore
import Foundation
import SwiftUI

enum PIPCursorGesture: Equatable, Sendable {
    case idle
    case move
    case singleClick
    case doubleClick
    case rightClick
    case dragging
    case scrolling(ScrollDirection)
    case typing
    case waiting
    case failed
}

/// Disassembled vector silhouette from `SkyComputerUseService` (`ComputerUse.AgentCursor.path(in:)` at `0x10013ee68`).
struct CodexAgentCursorShape: Shape {
    static let aspectRatio: CGFloat = 18.85 / 20.0
    static let tipAnchor = UnitPoint(x: 0.035, y: 0.036)

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let start = CGPoint(x: 0.00599 * w, y: 0.15864 * h)

        var path = Path()
        path.move(to: start)
        path.addCurve(
            to: CGPoint(x: 0.15158 * w, y: 0.00627 * h),
            control1: CGPoint(x: -0.02364 * w, y: 0.06456 * h),
            control2: CGPoint(x: 0.06169 * w, y: -0.02474 * h)
        )
        path.addLine(to: CGPoint(x: 0.87634 * w, y: 0.25652 * h))
        path.addCurve(
            to: CGPoint(x: 0.88794 * w, y: 0.48095 * h),
            control1: CGPoint(x: 0.97594 * w, y: 0.29096 * h),
            control2: CGPoint(x: 0.98340 * w, y: 0.43547 * h)
        )
        path.addLine(to: CGPoint(x: 0.59343 * w, y: 0.62108 * h))
        path.addLine(to: CGPoint(x: 0.45955 * w, y: 0.92925 * h))
        path.addCurve(
            to: CGPoint(x: 0.24510 * w, y: 0.91717 * h),
            control1: CGPoint(x: 0.41611 * w, y: 1.02925 * h),
            control2: CGPoint(x: 0.27801 * w, y: 1.02146 * h)
        )
        path.addLine(to: start)
        path.closeSubpath()
        return path
    }

    static func pointerSize(in previewRect: CGRect) -> CGSize {
        let h = min(max(previewRect.width * 0.033, 6.0), 14.5)
        return CGSize(width: h * aspectRatio, height: h)
    }

    static func centerPosition(forTip tip: CGPoint, size: CGSize) -> CGPoint {
        CGPoint(
            x: tip.x + size.width * (0.5 - tipAnchor.x),
            y: tip.y + size.height * (0.5 - tipAnchor.y)
        )
    }
}

struct PIPCursorMotion: Equatable, Sendable {
    var stretch: CGFloat = 1.0
    var tiltRadians: Double = 0.0

    var squashY: CGFloat {
        1.0 / sqrt(max(stretch, 0.5))
    }

    static func compute(from previous: CGPoint?, to current: CGPoint?) -> PIPCursorMotion {
        guard let previous, let current else { return .init() }
        let dx = current.x - previous.x
        let dy = current.y - previous.y
        let dist = hypot(dx, dy)
        guard dist >= 0.02 else { return .init() }
        let peak = min(1.0 + dist * 0.32, 1.16)
        let tilt = min(max(Double(dx) * 0.35, -0.16), 0.16)
        return PIPCursorMotion(stretch: peak, tiltRadians: tilt)
    }
}

enum PIPCursorEffects {
    static func classify(event: ActionEvent) -> PIPCursorGesture {
        if event.phase == .failed {
            return .failed
        }
        switch event.kind {
        case .click:
            let lower = event.label.lowercased()
            if lower.contains("right") || lower.contains("middle") {
                return .rightClick
            }
            if lower.contains("×2") || lower.contains("×3") || lower.contains("double") || lower.contains("triple") {
                return .doubleClick
            }
            return .singleClick
        case .release:
            return .singleClick
        case .drag, .hold:
            return .dragging
        case .move:
            return event.label.lowercased().hasPrefix("drag") ? .dragging : .move
        case .scroll:
            let lower = event.label.lowercased()
            if lower.contains("up") { return .scrolling(.up) }
            if lower.contains("left") { return .scrolling(.left) }
            if lower.contains("right") { return .scrolling(.right) }
            return .scrolling(.down)
        case .type, .key, .keyRelease:
            return .typing
        case .wait:
            return .waiting
        case .idle:
            return .idle
        }
    }
}
