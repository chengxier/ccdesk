import Foundation

public struct PerformanceSample: Codable, Equatable, Sendable {
    public let operation: String
    public let elapsedMilliseconds: Double
    public let success: Bool

    public init(operation: String, elapsedMilliseconds: Double, success: Bool) {
        self.operation = operation
        self.elapsedMilliseconds = elapsedMilliseconds
        self.success = success
    }
}

public struct LatencySummary: Codable, Equatable, Sendable {
    public let count: Int
    public let successCount: Int
    public let failureCount: Int
    public let p50: Double?
    public let p95: Double?
    public let minimum: Double?
    public let maximum: Double?

    public init(count: Int, successCount: Int = 0, failureCount: Int = 0,
                p50: Double?, p95: Double?, minimum: Double?, maximum: Double?) {
        self.count = count
        self.successCount = successCount
        self.failureCount = failureCount
        self.p50 = p50
        self.p95 = p95
        self.minimum = minimum
        self.maximum = maximum
    }
}

public actor PerformanceRecorder {
    private let sampleLimit: Int
    private var samplesByOperation: [String: [PerformanceSample]] = [:]

    public init(sampleLimit: Int = 512) { self.sampleLimit = max(1, sampleLimit) }

    public func record(_ sample: PerformanceSample) {
        guard sample.elapsedMilliseconds.isFinite, sample.elapsedMilliseconds >= 0 else { return }
        var operationSamples = samplesByOperation[sample.operation, default: []]
        operationSamples.append(sample)
        if operationSamples.count > sampleLimit {
            operationSamples.removeFirst(operationSamples.count - sampleLimit)
        }
        samplesByOperation[sample.operation] = operationSamples
    }

    public func summary(operation: String) -> LatencySummary {
        Self.summarize(samplesByOperation[operation, default: []])
    }

    public func summaries() -> [String: LatencySummary] {
        samplesByOperation.mapValues { values in
            Self.summarize(values)
        }
    }

    public func reset() { samplesByOperation.removeAll(keepingCapacity: true) }

    private static func summarize(_ samples: [PerformanceSample]) -> LatencySummary {
        let sorted = samples.map(\.elapsedMilliseconds).sorted()
        guard !sorted.isEmpty else {
            return LatencySummary(count: 0, p50: nil, p95: nil, minimum: nil, maximum: nil)
        }
        func percentile(_ p: Double) -> Double {
            let index = min(sorted.count - 1, max(0, Int(ceil(Double(sorted.count) * p)) - 1))
            return sorted[index]
        }
        let successCount = samples.reduce(into: 0) { count, sample in
            if sample.success { count += 1 }
        }
        return LatencySummary(count: sorted.count, successCount: successCount,
                              failureCount: sorted.count - successCount,
                              p50: percentile(0.5), p95: percentile(0.95),
                              minimum: sorted[0], maximum: sorted[sorted.count - 1])
    }
}
