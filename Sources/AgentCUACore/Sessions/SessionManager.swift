import Foundation

public enum SessionError: Error, Equatable, LocalizedError, Sendable {
    case busy(activeTitle: String)
    case notFound
    case controlNotGranted
    case invalidTitle

    public var errorDescription: String? {
        switch self {
        case .busy(let activeTitle): "The desktop is in use by ‘\(activeTitle)’. Close or stop that session first."
        case .notFound: "The session is closed, expired, or belongs to another agent. If the target app quit or its window closed, open a new session."
        case .controlNotGranted: "This agent was paired with observe-only access."
        case .invalidTitle: "A session title between 1 and 160 characters is required."
        }
    }
}

public actor SessionManager {
    private var active: AgentSession?
    private var observers: [UUID: AsyncStream<AgentSession?>.Continuation] = [:]

    public init() {}

    @discardableResult
    public func openSession(
        clientID: String,
        clientName: String,
        scope: ClientScope,
        title: String,
        target: CaptureTarget,
        delivery: DeliveryMode = .background,
        host: HostApplication? = nil
    ) throws -> AgentSession {
        if let active {
            throw SessionError.busy(activeTitle: active.title)
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, trimmedTitle.count <= 160 else { throw SessionError.invalidTitle }
        let session = AgentSession(
            clientID: clientID,
            clientName: clientName,
            scope: scope,
            title: trimmedTitle,
            target: target,
            delivery: delivery,
            host: host
        )
        active = session
        publish(session)
        return session
    }

    public func requireActiveSession(_ id: String, clientID: String, needsControl: Bool) throws -> AgentSession {
        guard let session = active, session.id == id, session.clientID == clientID, session.state == .active else {
            throw SessionError.notFound
        }
        if needsControl && session.scope != .control { throw SessionError.controlNotGranted }
        return session
    }

    public func closeSession(_ id: String, clientID: String) throws {
        guard let session = active, session.id == id, session.clientID == clientID else { throw SessionError.notFound }
        active = nil
        publish(nil)
    }

    /// Move an existing lease to a different window or display. The session id
    /// and client stay the same; the target generation is bumped so element
    /// references and coordinate plans from the previous target can be rejected.
    public func switchTarget(_ id: String, clientID: String, target: CaptureTarget) throws -> AgentSession {
        guard let session = active, session.id == id, session.clientID == clientID,
              session.state == .active else {
            throw SessionError.notFound
        }
        let next = AgentSession(
            id: session.id,
            clientID: session.clientID,
            clientName: session.clientName,
            scope: session.scope,
            title: session.title,
            target: target,
            createdAt: session.createdAt,
            state: .active,
            delivery: session.deliveryMode,
            host: session.host,
            targetGeneration: session.targetGeneration &+ 1,
            leaseNonce: session.leaseNonce
        )
        active = next
        publish(next)
        return next
    }

    public func closeSessions(for clientID: String) {
        guard active?.clientID == clientID else { return }
        active = nil
        publish(nil)
    }

    public func stopActiveSession() {
        guard active != nil else { return }
        active = nil
        publish(nil)
    }

    public func stopSession(ifMatching id: String) {
        guard active?.id == id else { return }
        active = nil
        publish(nil)
    }

    public func activeSession() -> AgentSession? { active }

    public func updates() -> AsyncStream<AgentSession?> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<AgentSession?>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.yield(active)
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        return stream
    }

    private func publish(_ session: AgentSession?) {
        for observer in observers.values { observer.yield(session) }
    }

    private func removeObserver(_ id: UUID) { observers.removeValue(forKey: id) }
}
