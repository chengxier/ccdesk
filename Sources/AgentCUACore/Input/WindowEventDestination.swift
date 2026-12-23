import AppKit
import CoreGraphics
import Darwin

/// A PID alone can deliver a perfectly valid click to the wrong document.
/// Carry the window-local and screen coordinates together. Never repair an
/// unsupported window route by posting to the global pointer stream.
struct WindowEventDestination: Sendable {
    let pid: pid_t
    let id: CGWindowID
    let bounds: ScreenRect
    let inactive: Bool
    var webContent = false
    var addsCommand: Bool { inactive && !webContent }
    typealias SetLocalPoint = @convention(c) (CGEvent, CGPoint) -> Void
    // This SPI is optional. Window-relative input is disabled if it disappears.
    private static let setLocalPoint: SetLocalPoint? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(symbol, to: SetLocalPoint.self)
    }()
    static var supported: Bool { setLocalPoint != nil }

    func validate(_ points: [ScreenPoint]) throws {
        guard Self.supported, id > 0, pid > 0, pid != getpid() else {
            throw InputControllerError.backgroundUnavailable("window-addressed pointer input is unavailable")
        }
        guard points.allSatisfy(bounds.contains) else { throw CoordinateMappingError.pointOutsideFrame }
        guard TargetCatalog.ownerPID(ofWindow: id) == pid else { throw InputControllerError.targetWindowUnavailable }
    }

    func stamp(_ event: CGEvent) {
        let point = event.location
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        if let windowField = CGEventField(rawValue: 51) {
            event.setIntegerValueField(windowField, value: Int64(id))
        }
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(id))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(id))
        Self.setLocalPoint?(event, CGPoint(x: point.x - bounds.x, y: point.y - bounds.y))
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
             .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            // Command on the local mouse event is AppKit's inactive-window
            // gesture. Do not send a separate keyboard event for this flag.
            if addsCommand { event.flags.insert(.maskCommand) }
            if event.getIntegerValueField(.mouseEventClickState) == 0 {
                event.setIntegerValueField(.mouseEventClickState, value: 1)
            }
        default: break
        }
    }
}

extension WindowEventDestination {
    /// The first click in an inactive WKWebView can be consumed solely to
    /// establish the key window. Make that transition local to the recipient.
    /// Never activate NSRunningApplication or send a global pointer event.
    func beginWebFocus() throws {
        try validate([])
        guard webContent, inactive, Self.canUseLocalFocus(pid) else {
            throw InputControllerError.backgroundUnavailable("web content is in a sibling of the user's key window")
        }
        // Keep the key-window transition away from all document content,
        // including custom title bars, and stamp both events with this ID.
        let outside = CGPoint(x: bounds.x - 16, y: bounds.y - 16)
        let pair = try [CGEventType.leftMouseDown, .leftMouseUp].map { type -> CGEvent in
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                      mouseCursorPosition: outside, mouseButton: .left) else {
                throw InputControllerError.eventCreationFailed
            }
            event.flags = []
            stamp(event)
            event.setIntegerValueField(.mouseEventSubtype, value: 3)
            return event
        }
        guard let notice = focusNotice(true) else { throw InputControllerError.eventCreationFailed }
        notice.postToPid(pid)
        for event in pair { event.postToPid(pid) }
    }

    func endWebFocus() {
        // A real user activation transfers ownership back to AppKit.
        guard Self.canUseLocalFocus(pid), TargetCatalog.ownerPID(ofWindow: id) == pid else { return }
        focusNotice(false)?.postToPid(pid)
    }

    private static func canUseLocalFocus(_ pid: pid_t) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != pid,
              let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return !app.isActive && !app.isTerminated && !app.isHidden
    }

    private func focusNotice(_ active: Bool) -> CGEvent? {
        let subtype: NSEvent.EventSubtype = active ? .applicationActivated : .applicationDeactivated
        guard let event = NSEvent.otherEvent(with: .appKitDefined, location: .zero,
            modifierFlags: active ? [.control, .option] : [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: active ? Int(id) : 0,
            context: nil, subtype: subtype.rawValue, data1: 0, data2: 0)?.cgEvent else { return nil }
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        if active, let field = CGEventField(rawValue: 51) {
            event.setIntegerValueField(field, value: Int64(id))
        }
        return event
    }
}
