import Foundation

public enum CaptureTarget: Codable, Equatable, Sendable {
    case browserTab(id: String)

    public var tabID: String? {
        if case .browserTab(let id) = self { return id }
        return nil
    }

    public var isDisplay: Bool {
        if case .display = self { return true }
        return false
    }

    case display(id: String)
    case window(id: UInt32)
}
