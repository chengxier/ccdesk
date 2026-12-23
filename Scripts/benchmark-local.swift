import AgentCUACore
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private struct BenchmarkMetric: Codable {
    let name: String
    let operationsPerSample: Int
    let summary: LatencySummary
    let medianMicrosecondsPerOperation: Double?
    let note: String
}

private struct BenchmarkReport: Codable {
    let generatedAt: String
    let operatingSystem: String
    let architecture: String
    let sampleCount: Int
    let warmupSamples: Int
    let fixture: String
    let maximumCoordinateRoundTripErrorPixels: Double
    let actionValidationChecksum: Double
    let encodedJPEGBytes: ClosedRange<Int>
    let metrics: [BenchmarkMetric]
    let scopeNote: String
}

@main
private struct LocalBenchmark {
    static func main() async throws {
        let sampleCount = try parseSampleCount(CommandLine.arguments)
        let warmupCount = min(10, max(3, sampleCount / 10))
        let recorder = PerformanceRecorder(sampleLimit: sampleCount + warmupCount)
        let coordinateCases = makeCoordinateCases()
        let image = try makeSyntheticImage(width: 2048, height: 1330)

        for _ in 0..<warmupCount {
            _ = try measureCoordinateBatch(coordinateCases, repetitions: 1_000)
            _ = try validateActionBatch(repetitions: 1_000)
            _ = try encodeJPEG(image)
        }

        var coordinateErrors: [Double] = []
        for _ in 0..<sampleCount {
            let started = DispatchTime.now().uptimeNanoseconds
            coordinateErrors.append(try measureCoordinateBatch(coordinateCases, repetitions: 1_000))
            await recorder.record(PerformanceSample(
                operation: "coordinate_round_trip_batch",
                elapsedMilliseconds: elapsedMilliseconds(since: started),
                success: coordinateErrors.last.map { $0 <= 0.000_001 } ?? false
            ))
        }

        var validationChecksums: [Double] = []
        for _ in 0..<sampleCount {
            let started = DispatchTime.now().uptimeNanoseconds
            validationChecksums.append(try validateActionBatch(repetitions: 1_000))
            await recorder.record(PerformanceSample(operation: "action_policy_validation_batch",
                                                    elapsedMilliseconds: elapsedMilliseconds(since: started),
                                                    success: true))
        }

        var encodedByteCounts: [Int] = []
        for _ in 0..<sampleCount {
            let started = DispatchTime.now().uptimeNanoseconds
            let encoded = try encodeJPEG(image)
            encodedByteCounts.append(encoded.count)
            await recorder.record(PerformanceSample(operation: "synthetic_jpeg_encode",
                                                    elapsedMilliseconds: elapsedMilliseconds(since: started),
                                                    success: !encoded.isEmpty))
        }

        let metrics = [
            makeMetric("coordinate_round_trip_batch", operations: 1_000,
                       summary: await recorder.summary(operation: "coordinate_round_trip_batch"),
                       note: "1,000 point→screen→pixel round trips per sample, distributed across four frame geometries. This validates the transform math only; it is not a physical click-error measurement."),
            makeMetric("action_policy_validation_batch", operations: 1_000,
                       summary: await recorder.summary(operation: "action_policy_validation_batch"),
                       note: "Validates 1,000 bounded synthetic click requests per sample. It does not post input to macOS."),
            makeMetric("synthetic_jpeg_encode", operations: 1,
                       summary: await recorder.summary(operation: "synthetic_jpeg_encode"),
                       note: "Encodes a generated 2048×1330 UI-like fixture at JPEG quality 0.68; no desktop screenshot or user content is read.")
        ]

        let report = BenchmarkReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: architectureName(),
            sampleCount: sampleCount,
            warmupSamples: warmupCount,
            fixture: "synthetic 2048×1330 image; four Retina/scaled/nonzero-origin coordinate geometries",
            maximumCoordinateRoundTripErrorPixels: coordinateErrors.max() ?? 0,
            actionValidationChecksum: validationChecksums.reduce(0, +),
            encodedJPEGBytes: (encodedByteCounts.min() ?? 0)...(encodedByteCounts.max() ?? 0),
            metrics: metrics,
            scopeNote: "Synthetic local baseline only. It excludes ScreenCaptureKit, the MCP socket and image transfer, OS input delivery, SwiftUI/WindowServer presentation, Agent reasoning, and provider latency."
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let output = try encoder.encode(report)
        FileHandle.standardOutput.write(output)
        FileHandle.standardOutput.write(Data([0x0A]))

        // Keep results observable in optimized builds and make accidental fixture changes visible.
        guard coordinateErrors.allSatisfy({ $0 <= 0.000_001 }),
              !validationChecksums.isEmpty,
              encodedByteCounts.allSatisfy({ $0 > 0 }) else {
            throw BenchmarkError.invalidResult
        }
    }

    private static func makeMetric(_ name: String, operations: Int, summary: LatencySummary,
                                   note: String) -> BenchmarkMetric {
        BenchmarkMetric(name: name, operationsPerSample: operations, summary: summary,
                        medianMicrosecondsPerOperation: summary.p50.map { $0 * 1_000 / Double(operations) },
                        note: note)
    }

    private static func parseSampleCount(_ arguments: [String]) throws -> Int {
        guard let index = arguments.firstIndex(of: "--samples") else { return 100 }
        guard arguments.indices.contains(index + 1), let count = Int(arguments[index + 1]), (10...1_000).contains(count) else {
            throw BenchmarkError.invalidSampleCount
        }
        return count
    }

    private static func makeCoordinateCases() -> [FrameSnapshot] {
        [
            FrameSnapshot(capturedAtMonotonicNanoseconds: 1, pixelWidth: 2048, pixelHeight: 1330,
                          logicalBounds: ScreenRect(x: 0, y: 0, width: 1512, height: 982), jpeg: Data()),
            FrameSnapshot(capturedAtMonotonicNanoseconds: 1, pixelWidth: 1920, pixelHeight: 1080,
                          logicalBounds: ScreenRect(x: 0, y: 0, width: 1920, height: 1080), jpeg: Data()),
            FrameSnapshot(capturedAtMonotonicNanoseconds: 1, pixelWidth: 1600, pixelHeight: 1200,
                          logicalBounds: ScreenRect(x: -900, y: 70, width: 1000, height: 700),
                          contentRectPixels: ScreenRect(x: 100, y: 100, width: 1400, height: 980), jpeg: Data()),
            FrameSnapshot(capturedAtMonotonicNanoseconds: 1, pixelWidth: 2048, pixelHeight: 1280,
                          logicalBounds: ScreenRect(x: 1512, y: -220, width: 1280, height: 800), jpeg: Data())
        ]
    }

    private static func measureCoordinateBatch(_ frames: [FrameSnapshot], repetitions: Int) throws -> Double {
        var maximumError = 0.0
        for index in 0..<repetitions {
            let frame = frames[index % frames.count]
            let xFraction = Double((index * 37) % 997 + 1) / 1_000
            let yFraction = Double((index * 61) % 991 + 1) / 1_000
            let content = frame.contentRectPixels ?? ScreenRect(x: 0, y: 0,
                                                                 width: Double(frame.pixelWidth),
                                                                 height: Double(frame.pixelHeight))
            let pixelX = content.x + content.width * xFraction
            let pixelY = content.y + content.height * yFraction
            let screen = try CoordinateMapper.screenPoint(pixelX: pixelX, pixelY: pixelY, in: frame)
            let returnedPixel = try CoordinateMapper.pixelPoint(screenPoint: screen, in: frame)
            maximumError = max(maximumError, abs(returnedPixel.x - pixelX), abs(returnedPixel.y - pixelY))
        }
        return maximumError
    }

    private static func validateActionBatch(repetitions: Int) throws -> Double {
        var checksum = 0.0
        for index in 0..<repetitions {
            let x = Double(index % 2048) + 0.25
            let y = Double(index % 1330) + 0.5
            try ActionPolicy.validate(.clickPoint(frameID: "synthetic-frame", x: x, y: y))
            checksum += x + y
        }
        return checksum
    }

    private static func makeSyntheticImage(width: Int, height: Int) throws -> CGImage {
        guard let context = CGContext(data: nil, width: width, height: height,
                                     bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else {
            throw BenchmarkError.imageCreationFailed
        }
        context.setFillColor(red: 0.94, green: 0.95, blue: 0.97, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for row in 0..<18 {
            for column in 0..<12 {
                let hue = Double((row * 17 + column * 29) % 100) / 100
                context.setFillColor(red: 0.15 + hue * 0.45, green: 0.22 + hue * 0.35,
                                     blue: 0.35 + hue * 0.3, alpha: 1)
                context.fill(CGRect(x: column * 160 + 10, y: row * 70 + 8,
                                    width: 112 + (column % 3) * 8, height: 22 + (row % 2) * 8))
            }
        }
        guard let image = context.makeImage() else { throw BenchmarkError.imageCreationFailed }
        return image
    }

    private static func encodeJPEG(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData,
                                                                UTType.jpeg.identifier as CFString, 1, nil) else {
            throw BenchmarkError.jpegEncodingFailed
        }
        CGImageDestinationAddImage(destination, image,
                                  [kCGImageDestinationLossyCompressionQuality: 0.68] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw BenchmarkError.jpegEncodingFailed }
        return output as Data
    }

    private static func elapsedMilliseconds(since started: UInt64) -> Double {
        let ended = DispatchTime.now().uptimeNanoseconds
        return Double(ended >= started ? ended - started : 0) / 1_000_000
    }

    private static func architectureName() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }
}

private enum BenchmarkError: Error {
    case invalidSampleCount
    case invalidResult
    case imageCreationFailed
    case jpegEncodingFailed
}
