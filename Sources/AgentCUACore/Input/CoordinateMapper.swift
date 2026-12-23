import Foundation

public enum CoordinateMappingError: Error, Equatable, LocalizedError, Sendable {
    case invalidFrameGeometry
    case pointOutsideFrame
    case windowGeometryChanged

    public var errorDescription: String? {
        switch self {
        case .invalidFrameGeometry: "The screenshot does not contain valid pixel and screen dimensions."
        case .pointOutsideFrame: "The pixel coordinate is outside the screenshot."
        case .windowGeometryChanged: "The selected window moved or changed size since this screenshot. Request a fresh screenshot before acting."
        }
    }
}

public enum CoordinateMapper {
    /// ScreenCaptureKit and WindowServer can differ by a fraction of a point.
    /// A larger change invalidates screenshot coordinates for a window target.
    static func validateWindowGeometry(captured: ScreenRect, current: ScreenRect) throws {
        let values = [captured.x, captured.y, captured.width, captured.height,
                      current.x, current.y, current.width, current.height]
        guard values.allSatisfy(\.isFinite), captured.width > 0, captured.height > 0,
              current.width > 0, current.height > 0 else {
            throw CoordinateMappingError.invalidFrameGeometry
        }
        let tolerance = 1.0
        guard abs(captured.x - current.x) <= tolerance,
              abs(captured.y - current.y) <= tolerance,
              abs(captured.width - current.width) <= tolerance,
              abs(captured.height - current.height) <= tolerance else {
            throw CoordinateMappingError.windowGeometryChanged
        }
    }

    public static func screenPoint(pixelX: Double, pixelY: Double, in frame: FrameSnapshot) throws -> ScreenPoint {
        let bounds = frame.logicalBounds
        let content = frame.contentRectPixels ?? ScreenRect(x: 0, y: 0,
                                                           width: Double(frame.pixelWidth), height: Double(frame.pixelHeight))
        guard frame.pixelWidth > 0, frame.pixelHeight > 0,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.x.isFinite, bounds.y.isFinite,
              bounds.width > 0, bounds.height > 0,
              content.x.isFinite, content.y.isFinite,
              content.width.isFinite, content.height.isFinite,
              content.width > 0, content.height > 0 else {
            throw CoordinateMappingError.invalidFrameGeometry
        }
        guard pixelX.isFinite, pixelY.isFinite,
              pixelX >= 0, pixelY >= 0,
              pixelX < Double(frame.pixelWidth), pixelY < Double(frame.pixelHeight) else {
            throw CoordinateMappingError.pointOutsideFrame
        }
        guard pixelX >= content.x, pixelY >= content.y,
              pixelX < content.x + content.width, pixelY < content.y + content.height else {
            throw CoordinateMappingError.pointOutsideFrame
        }
        return ScreenPoint(
            x: bounds.x + (pixelX - content.x) * bounds.width / content.width,
            y: bounds.y + (pixelY - content.y) * bounds.height / content.height
        )
    }

    public static func pixelPoint(screenPoint: ScreenPoint, in frame: FrameSnapshot) throws -> ScreenPoint {
        let bounds = frame.logicalBounds
        let content = frame.contentRectPixels ?? ScreenRect(x: 0, y: 0,
                                                           width: Double(frame.pixelWidth), height: Double(frame.pixelHeight))
        guard frame.pixelWidth > 0, frame.pixelHeight > 0,
              bounds.x.isFinite, bounds.y.isFinite, bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0,
              content.x.isFinite, content.y.isFinite, content.width.isFinite, content.height.isFinite,
              content.width > 0, content.height > 0,
              screenPoint.x.isFinite, screenPoint.y.isFinite else {
            throw CoordinateMappingError.invalidFrameGeometry
        }
        guard bounds.contains(screenPoint) else { throw CoordinateMappingError.pointOutsideFrame }
        let x = content.x + (screenPoint.x - bounds.x) * content.width / bounds.width
        let y = content.y + (screenPoint.y - bounds.y) * content.height / bounds.height
        guard x >= content.x, y >= content.y,
              x < content.x + content.width, y < content.y + content.height else {
            throw CoordinateMappingError.pointOutsideFrame
        }
        return ScreenPoint(x: x, y: y)
    }
}
