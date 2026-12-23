import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct ForegroundAppInfo: Codable, Equatable, Sendable {
    public let name: String
    public let pid: Int32

    public init(name: String, pid: Int32) {
        self.name = name
        self.pid = pid
    }
}

public struct CaptureWindow: Codable, Equatable, Identifiable, Sendable {
    public let id: UInt32
    public let appName: String
    public let title: String
    public let bounds: ScreenRect
    public let isOnScreen: Bool
    /// Window-server stacking order, 0 = frontmost. Same-titled windows are
    /// otherwise indistinguishable, and the covered one is the larger index.
    public let zIndex: Int

    public init(id: UInt32, appName: String, title: String, bounds: ScreenRect, isOnScreen: Bool,
                zIndex: Int = 0) {
        self.id = id
        self.appName = appName
        self.title = title
        self.bounds = bounds
        self.isOnScreen = isOnScreen
        self.zIndex = zIndex
    }
}

public struct CaptureDisplay: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let bounds: ScreenRect
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(id: String, name: String, bounds: ScreenRect, pixelWidth: Int, pixelHeight: Int) {
        self.id = id
        self.name = name
        self.bounds = bounds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

public enum TargetCatalog {
    public static func windows() async throws -> [CaptureWindow] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        // CGWindowList returns front-to-back; SCShareableContent does not promise
        // any order. Keep the window-server order so a caller can say which of two
        // identical windows is in front without guessing.
        let order = zOrderByWindowID()
        return content.windows
            .filter { $0.isOnScreen && $0.frame.width > 40 && $0.frame.height > 40 }
            .map { window in
                CaptureWindow(
                    id: window.windowID,
                    appName: window.owningApplication?.applicationName ?? "Unknown app",
                    title: window.title?.isEmpty == false ? window.title! : "Untitled window",
                    bounds: ScreenRect(
                        x: window.frame.origin.x,
                        y: window.frame.origin.y,
                        width: window.frame.width,
                        height: window.frame.height
                    ),
                    isOnScreen: window.isOnScreen,
                    zIndex: order[window.windowID] ?? max(order.count, 1)
                )
            }
            .sorted { $0.zIndex < $1.zIndex }
    }

    private static func zOrderByWindowID() -> [UInt32: Int] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var order: [UInt32: Int] = [:]
        for (index, row) in rows.enumerated() {
            guard let number = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  order[number] == nil else { continue }
            order[number] = index
        }
        return order
    }

    public static func displays() async throws -> [CaptureDisplay] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return content.displays.map { display in
            let pointPixelScale: Double
            if #available(macOS 14.0, *) {
                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                pointPixelScale = Double(filter.pointPixelScale)
            } else {
                pointPixelScale = Self.legacyDisplayPixelScale(display)
            }
            let pixels = pixelDimensions(width: display.width, height: display.height,
                                         pointPixelScale: pointPixelScale)
            return CaptureDisplay(
                id: String(display.displayID),
                name: "Display \(display.displayID)",
                bounds: ScreenRect(
                    x: display.frame.origin.x,
                    y: display.frame.origin.y,
                    width: display.frame.width,
                    height: display.frame.height
                ),
                pixelWidth: pixels.width,
                pixelHeight: pixels.height
            )
        }
    }

    /// The application the user currently has in front. Callers compare it with
    /// the session target so a whole-screen observation can say, in words, whose
    /// window is on top.
    @MainActor
    public static func foregroundApp() -> ForegroundAppInfo? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let name = app.localizedName ?? app.bundleIdentifier ?? "Unknown app"
        return ForegroundAppInfo(name: name, pid: app.processIdentifier)
    }

    /// Owner process of a specific window, without asking the app for its AX tree.
    public static func ownerPID(ofWindow windowID: UInt32) -> pid_t? {
        let rows = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowID)) as? [[String: Any]]) ?? []
        guard let row = rows.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID }),
              let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0 else { return nil }
        return pid_t(pid)
    }

    static func pixelDimensions(width: Int, height: Int, pointPixelScale: Double) -> (width: Int, height: Int) {
        let scale = pointPixelScale.isFinite && pointPixelScale > 0 ? pointPixelScale : 1
        return (
            width: max(1, Int((Double(width) * scale).rounded())),
            height: max(1, Int((Double(height) * scale).rounded()))
        )
    }

    private static func legacyDisplayPixelScale(_ display: SCDisplay) -> Double {
        let horizontal = Double(CGDisplayPixelsWide(display.displayID)) / Double(max(display.width, 1))
        let vertical = Double(CGDisplayPixelsHigh(display.displayID)) / Double(max(display.height, 1))
        let scale = min(horizontal, vertical)
        return scale.isFinite && scale > 0 ? scale : 1
    }
}
