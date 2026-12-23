import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ZoomSnapshot: Sendable {
    public let sourceFrameID: String
    public let sourceRegionPixels: ScreenRect
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let captureMode: String
    public let jpeg: Data

    public init(sourceFrameID: String, sourceRegionPixels: ScreenRect, pixelWidth: Int, pixelHeight: Int,
                captureMode: String = "frame_crop", jpeg: Data) {
        self.sourceFrameID = sourceFrameID
        self.sourceRegionPixels = sourceRegionPixels
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.captureMode = captureMode
        self.jpeg = jpeg
    }

    public static func crop(_ image: CGImage, sourceFrameID: String, sourceRegionPixels: ScreenRect,
                            cropRect: CGRect, captureMode: String = "frame_crop") throws -> ZoomSnapshot {
        let integral = cropRect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !integral.isNull, !integral.isEmpty, let cropped = image.cropping(to: integral) else {
            throw ZoomSnapshotError.invalidRegion
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ZoomSnapshotError.encodingFailed
        }
        CGImageDestinationAddImage(destination, cropped, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ZoomSnapshotError.encodingFailed }
        return ZoomSnapshot(sourceFrameID: sourceFrameID, sourceRegionPixels: sourceRegionPixels,
                            pixelWidth: cropped.width, pixelHeight: cropped.height,
                            captureMode: captureMode, jpeg: output as Data)
    }

    public static func crop(_ frame: FrameSnapshot, sourceRegionPixels: ScreenRect) throws -> ZoomSnapshot {
        guard let source = CGImageSourceCreateWithData(frame.jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ZoomSnapshotError.encodingFailed
        }
        return try crop(image, sourceFrameID: frame.id, sourceRegionPixels: sourceRegionPixels,
                        cropRect: CGRect(x: sourceRegionPixels.x, y: sourceRegionPixels.y,
                                         width: sourceRegionPixels.width, height: sourceRegionPixels.height))
    }
}

public enum ZoomSnapshotError: Error, Equatable, LocalizedError, Sendable {
    case invalidRegion
    case unavailable
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .invalidRegion: "The zoom region is empty or outside the screenshot."
        case .unavailable: "High-resolution zoom is unavailable for this capture target."
        case .encodingFailed: "The zoom image could not be encoded."
        }
    }
}
