import Foundation

public actor ActionEventHub {
    private var latestBySession: [String: ActionEvent] = [:]
    private var continuations: [String: [UUID: AsyncStream<ActionEvent>.Continuation]] = [:]

    public init() {}

    public func publish(_ event: ActionEvent) {
        latestBySession[event.sessionID] = event
        if let subscriptions = continuations[event.sessionID] {
            for continuation in subscriptions.values { continuation.yield(event) }
        }
    }

    /// Republish the latest completion for this action with its postcondition
    /// verdict, so the PIP can say "verified" without another action dispatch.
    public func publishVerdict(sessionID: String, actionID: String, effect: ActionEffect) {
        guard let latest = latestBySession[sessionID], latest.actionID == actionID else { return }
        publish(latest.withEffect(effect))
    }

    public func events(sessionID: String) -> AsyncStream<ActionEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ActionEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        if let latest = latestBySession[sessionID] { continuation.yield(latest) }
        continuations[sessionID, default: [:]][id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.remove(id, sessionID: sessionID) }
        }
        return stream
    }

    public func closeSession(_ sessionID: String) {
        latestBySession.removeValue(forKey: sessionID)
        let active = continuations.removeValue(forKey: sessionID).map { Array($0.values) } ?? []
        active.forEach { $0.finish() }
    }

    private func remove(_ id: UUID, sessionID: String) {
        continuations[sessionID]?.removeValue(forKey: id)
        if continuations[sessionID]?.isEmpty == true { continuations.removeValue(forKey: sessionID) }
    }
}
