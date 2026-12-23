import CoreGraphics
import Foundation

enum NativeInputEventKind: Equatable {
    case keyboard
    case pointer
}

enum NativeInputEventRoute: Equatable {
    case system
    case process(pid_t)
}

/// Routing rule for a synthesized input event.
///
/// A window session always carries the target process id, so both pointer and
/// keyboard events are posted straight to that process: the system pointer
/// stream must stay untouched while a background lease is active, otherwise the
/// user's real cursor and whatever window sits under it receive the event.
/// Only calls without a target process (display sessions, which require the
/// explicit foreground opt-in) fall back to the HID stream.
enum NativeInputEventRouter {
    static func route(for kind: NativeInputEventKind, targetPID: pid_t?) -> NativeInputEventRoute {
        if let targetPID, targetPID > 0 {
            return .process(targetPID)
        }
        return .system
    }
}
