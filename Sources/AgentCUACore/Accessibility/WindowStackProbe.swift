import CoreGraphics
import Foundation

/// One entry of the WindowServer's front-to-back window stack.
public struct WindowStackEntry: Sendable {
    public let windowID: UInt32
    public let ownerPID: pid_t
    public let ownerName: String?
    public let layer: Int
    public let alpha: Double
    public let bounds: CGRect
}

public enum PointerReachability: Sendable, Equatable {
    /// Nothing of another application sits above the target at that point.
    case reachable
    /// Another application's window is above the target at that point.
    case covered(app: String, windowID: UInt32)
    /// Another window of the *same* application is above the target at that
    /// point. Events posted to the process are then routed to that sibling, so
    /// acting here without raising first means acting on the wrong window.
    case coveredBySibling(windowID: UInt32)
    /// No window of the target application covers the point at all.
    case outsideTarget
}

/// Decides whether a synthetic pointer event can reach the target window using
/// the WindowServer window stack only.
///
/// The previous implementation asked the target application's accessibility
/// server for the element at each point (`AXUIElementCopyElementAtPosition`).
/// That answers a different question, costs a cross-process round trip per
/// point with a 250 ms timeout, and fails outright when an app's AX server
/// answers `cannotComplete` (-25204) even though the app is perfectly
/// clickable — which turned every click into a ~2.4 s failure. Window order is
/// the property that actually decides event routing for a click posted at a
/// screen point, and one `CGWindowListCopyWindowInfo` call answers it for all
/// points at once.
public enum WindowStackProbe {
    /// Front-to-back entries. `CGWindowListCopyWindowInfo(.optionOnScreenOnly)`
    /// returns the list in front-to-back order on macOS.
    public static func entries() -> [WindowStackEntry] {
        let rows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                               kCGNullWindowID) as? [[String: Any]]) ?? []
        return rows.compactMap { row in
            guard let windowID = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let boundsDict = row[kCGWindowBounds as String] as? [String: NSNumber],
                  let x = boundsDict["X"]?.doubleValue, let y = boundsDict["Y"]?.doubleValue,
                  let width = boundsDict["Width"]?.doubleValue,
                  let height = boundsDict["Height"]?.doubleValue,
                  [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 else {
                return nil
            }
            let alpha = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            return WindowStackEntry(windowID: windowID, ownerPID: pid,
                                    ownerName: row[kCGWindowOwnerName as String] as? String,
                                    layer: layer, alpha: alpha,
                                    bounds: CGRect(x: x, y: y, width: width, height: height))
        }
    }

    /// - Parameters:
    ///   - ignoringPIDs: process ids whose windows must not count as blockers.
    ///     This app's own floating preview is such a window: it is a preview
    ///     panel, and window-targeted actions post their events directly to the
    ///     target process, so the panel cannot intercept them.
    public static func reachability(at point: CGPoint, targetWindowID: UInt32?, targetPID: pid_t,
                                    ignoringPIDs: Set<pid_t> = [],
                                    entries: [WindowStackEntry]? = nil) -> PointerReachability {
        for entry in entries ?? Self.entries() {
            guard entry.layer == 0, entry.alpha > 0.01, entry.bounds.contains(point) else { continue }
            if entry.ownerPID == targetPID {
                if let targetWindowID, entry.windowID != targetWindowID {
                    // A sibling window of the same application is above the
                    // target: not a foreign obstruction, but the target has to
                    // be raised before anything is posted at this point.
                    return .coveredBySibling(windowID: entry.windowID)
                }
                return .reachable
            }
            if ignoringPIDs.contains(entry.ownerPID) { continue }
            return .covered(app: entry.ownerName ?? "another application", windowID: entry.windowID)
        }
        return .outsideTarget
    }
}
