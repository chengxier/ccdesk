import Foundation

/// Read the UI before choosing the frame: an AX query may wait while the target
/// drains queued input, making a frame chosen before that query obsolete.
struct FinalBatchObservation: Sendable {
    let accessibility: AccessibilitySnapshot?
    let accessibilityError: String?
    let frame: FrameSnapshot?
    let frameWarning: String?

    static func read(
        sessionID: String,
        frameHub: FrameHub,
        captureFrame: Bool,
        readAccessibility: @Sendable () async -> (AccessibilitySnapshot?, String?)
    ) async -> FinalBatchObservation {
        let (snapshot, accessibilityError) = await readAccessibility()
        guard captureFrame else {
            return Self(accessibility: snapshot, accessibilityError: accessibilityError,
                        frame: nil, frameWarning: nil)
        }
        let after = DispatchTime.now().uptimeNanoseconds
            &+ UInt64(ActionBatchRunner.finalFrameMinimumRenderDelayMilliseconds) * 1_000_000
        do {
            let frame = try await frameHub.frame(after: after, sessionID: sessionID,
                                                maxLongEdge: 2048, timeoutMilliseconds: 750)
            return Self(accessibility: snapshot, accessibilityError: accessibilityError, frame: frame,
                        frameWarning: frame == nil ? "The actions were sent, but no screenshot arrived after the final accessibility read. Observe again before verifying the outcome." : nil)
        } catch {
            return Self(accessibility: snapshot, accessibilityError: accessibilityError, frame: nil,
                        frameWarning: "The actions were sent, but the final screenshot could not be captured: \(error.localizedDescription)")
        }
    }
}
