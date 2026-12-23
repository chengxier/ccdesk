import Foundation

public enum SessionState: String, Codable, Sendable {
    case acquiring
    case active
    case stopping
    case closed
}

public enum ClientScope: String, Codable, Sendable {
    case observe
    case control
}

/// How pointer events reach the target application.
///
/// `background` (default) posts events straight to the target process and never
/// raises or activates it: the user keeps their own frontmost window and watches
/// the agent work in the floating preview. `foreground` brings the target forward
/// first, for windows that refuse input while inactive.
public enum DeliveryMode: String, Codable, Sendable {
    case background
    case foreground
}

public struct AgentSession: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let clientID: String
    public let clientName: String
    public let scope: ClientScope
    public let title: String
    public let target: CaptureTarget
    public let createdAt: Date
    public var state: SessionState
    public let delivery: DeliveryMode?
    /// The application that actually opened the connection, resolved from the
    /// peer socket. `clientName` is only the pairing label.
    public let host: HostApplication?
    /// Bumped whenever the session's target changes, so a caller can tell that an
    /// element reference or coordinate plan belongs to an older target.
    public let targetGeneration: UInt64
    /// Per-lease nonce. A request id that embeds it cannot be replayed against a
    /// later lease, even if the session id happens to be reused.
    public let leaseNonce: String

    public init(
        id: String = UUID().uuidString,
        clientID: String,
        clientName: String,
        scope: ClientScope,
        title: String,
        target: CaptureTarget,
        createdAt: Date = Date(),
        state: SessionState = .active,
        delivery: DeliveryMode = .background,
        host: HostApplication? = nil,
        targetGeneration: UInt64 = 1,
        leaseNonce: String = UUID().uuidString
    ) {
        self.id = id
        self.clientID = clientID
        self.clientName = clientName
        self.scope = scope
        self.title = title
        self.target = target
        self.createdAt = createdAt
        self.state = state
        self.delivery = delivery
        self.host = host
        self.targetGeneration = targetGeneration
        self.leaseNonce = leaseNonce
    }

    /// Sessions created before this field existed decode with `nil`, which is
    /// the background behaviour they already relied on in practice.
    public var deliveryMode: DeliveryMode { delivery ?? .background }
}
