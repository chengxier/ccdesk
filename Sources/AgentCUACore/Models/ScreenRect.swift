import Foundation

public struct ScreenPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct ScreenRect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func contains(_ point: ScreenPoint) -> Bool {
        point.x.isFinite && point.y.isFinite && width > 0 && height > 0 &&
            point.x >= x && point.y >= y && point.x < x + width && point.y < y + height
    }
}

public struct CursorPositionSnapshot: Codable, Equatable, Sendable {
    public let frameID: String
    public let pixelX: Double
    public let pixelY: Double

    public init(frameID: String, pixelX: Double, pixelY: Double) {
        self.frameID = frameID
        self.pixelX = pixelX
        self.pixelY = pixelY
    }
}
