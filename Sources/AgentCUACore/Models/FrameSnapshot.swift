import Foundation

public struct FrameSnapshot: Codable, Equatable, Sendable {
    public let id: String
    public let capturedAtMonotonicNanoseconds: UInt64
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let logicalBounds: ScreenRect
    public let contentRectPixels: ScreenRect?
    public let jpeg: Data

    public init(
        id: String = UUID().uuidString,
        capturedAtMonotonicNanoseconds: UInt64,
        pixelWidth: Int,
        pixelHeight: Int,
        logicalBounds: ScreenRect,
        contentRectPixels: ScreenRect? = nil,
        jpeg: Data
    ) {
        self.id = id
        self.capturedAtMonotonicNanoseconds = capturedAtMonotonicNanoseconds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.logicalBounds = logicalBounds
        self.contentRectPixels = contentRectPixels
        self.jpeg = jpeg
    }
}
