import AppKit
import SwiftUI

/// Receives only the exposed image, underneath the hover controls. Use
/// window-local events so a pointer owned by another process is never moved.
/// NSWindow moves immediately, independent of the JPEG and SwiftUI cadence.
struct PreviewDragSurface: NSViewRepresentable {
    let onDown: () -> Void
    let onClick: () -> Void
    let onMove: (CGPoint) -> Void
    let onRelease: (PreviewStackMotion.Drag, Bool) -> Void

    func makeNSView(context: Context) -> Surface {
        let surface = Surface()
        surface.onDown = onDown
        surface.onClick = onClick
        surface.onMove = onMove
        surface.onRelease = onRelease
        return surface
    }
    func updateNSView(_ view: Surface, context: Context) {
        view.onDown = onDown
        view.onClick = onClick
        view.onMove = onMove
        view.onRelease = onRelease
    }

    final class Surface: NSView {
        var onDown: () -> Void = {}
        var onClick: () -> Void = {}
        var onMove: (CGPoint) -> Void = { _ in }
        var onRelease: (PreviewStackMotion.Drag, Bool) -> Void = { _, _ in }
        private var drag = PreviewStackMotion.Drag(timestamp: 0)
        private var lastPoint = CGPoint.zero
        private var anchor: CGPoint?
        private var startFrame = CGRect.zero
        private var dragging = false
        private var pendingClick: (() -> Void)?
        override var acceptsFirstResponder: Bool { false }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            pendingClick = onClick
            onDown()
            startFrame = window.frame
            lastPoint = screenLocation(event, window)
            anchor = lastPoint
            drag = PreviewStackMotion.Drag(timestamp: event.timestamp)
            dragging = false
        }

        private func screenLocation(_ event: NSEvent, _ window: NSWindow) -> CGPoint {
            if let point = event.cgEvent?.location {
                return CGPoint(x: point.x, y: -point.y)
            }
            return window.convertPoint(toScreen: event.locationInWindow)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let anchor else { return }
            let p = screenLocation(event, window)
            let dx = p.x - anchor.x
            let dy = p.y - anchor.y
            if !dragging && hypot(dx, dy) < PreviewStackMotion.Drag.threshold { return }
            dragging = true
            let destination = CGPoint(x: startFrame.minX + dx, y: startFrame.minY + dy)
            if p != lastPoint {
                drag.record(delta: CGPoint(x: p.x - lastPoint.x, y: lastPoint.y - p.y), at: event.timestamp)
                lastPoint = p
            }
            let before = window.frame.origin
            if before != destination {
                window.setFrameOrigin(destination)
                let after = window.frame.origin
                if before != after {
                    onMove(CGPoint(x: after.x - before.x, y: before.y - after.y))
                }
            }
        }

        override func mouseUp(with event: NSEvent) {
            defer { anchor = nil; dragging = false; pendingClick = nil }
            guard let anchor, let window, window.isVisible else { return }
            if dragging {
                mouseDragged(with: event)
                onRelease(drag, event.modifierFlags.contains(.option))
            } else {
                let p = screenLocation(event, window)
                guard hypot(p.x - anchor.x, p.y - anchor.y) < PreviewStackMotion.Drag.threshold else { return }
                pendingClick?()
            }
        }
    }
}
