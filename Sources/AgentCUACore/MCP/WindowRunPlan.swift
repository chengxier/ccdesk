import Foundation

/// Fully parsed before starting a lease. No code, fuzzy selectors or sleeps.
struct WindowRunPlan: Sendable {
    enum Step: Equatable, Sendable {
        case expect(String), click(String), fill(String, String), read, window(UInt32)
    }

    let requestID: String
    let title: String
    let app: String?
    let windowTitle: String?
    let windowID: UInt32?
    let steps: [Step]
    let keepOpen: Bool

    private static func label(_ value: JSONValue?, limit: Int = 499) throws -> String {
        guard case .string(let input) = value, input.count <= limit, !normalized(input).isEmpty else {
            throw ToolArgumentError.invalid("Use a non-empty exact label or identifier.")
        }
        return input
    }

    static func normalized(_ s: String) -> String {
        s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func id(_ value: JSONValue) throws -> UInt32 {
        guard case .number(let n) = value, let id = UInt32(exactly: n), id > 0 else {
            throw ToolArgumentError.invalid("Use a positive integer window_id.")
        }
        return id
    }

    init(_ args: [String: JSONValue]) throws {
        guard Set(args.keys).isSubset(of: ["request_id", "title", "app", "window_title", "window_id", "steps", "keep_open"]),
              case .array(let raw) = args["steps"], (1...16).contains(raw.count) else {
            throw ToolArgumentError.invalid("Expected 1–16 ordered steps and no extra arguments.")
        }
        requestID = try Self.label(args["request_id"], limit: 128)
        app = try args["app"].map { try Self.label($0) }
        windowTitle = try args["window_title"].map { try Self.label($0) }
        // A leading window-selection step also identifies the initial window.
        // Resolve the exact ID before considering any app/title matches.
        let firstID: JSONValue?
        if case .object(let first) = raw.first { firstID = first["window_id"] } else { firstID = nil }
        windowID = try (args["window_id"] ?? firstID).map(Self.id)
        guard windowID != nil || app != nil else { throw ToolArgumentError.invalid("Specify window_id or app.") }
        title = try args["title"].map { try Self.label($0, limit: 128) } ?? app ?? "Window task"
        guard case .bool(let keep) = args["keep_open"] ?? .bool(false) else {
            throw ToolArgumentError.invalid("keep_open must be boolean.")
        }
        keepOpen = keep
        steps = try raw.map { value in
            guard case .object(let step) = value else { throw ToolArgumentError.invalid("Invalid step.") }
            if step.count == 1 {
                if let v = step["expect"] { return .expect(try Self.label(v)) }
                if let v = step["click"] { return .click(try Self.label(v)) }
                if let v = step["window_id"] { return .window(try Self.id(v)) }
                if step["read"] == .bool(true) { return .read }
            }
            if step.count == 2, let v = step["fill"], case .string(let text) = step["text"],
               !text.isEmpty, text.utf8.count <= 8192 {
                return .fill(try Self.label(v), text)
            }
            throw ToolArgumentError.invalid("Each step is one of expect, click, fill with text, read:true, or window_id.")
        }
    }

    var needsControl: Bool {
        steps.contains { switch $0 { case .expect, .read: false; default: true } }
    }

    func resolve(_ windows: [CaptureWindow]) throws -> UInt32 {
        let found = windows.filter { window in
            window.isOnScreen && (windowID == nil || windowID == window.id) &&
                (app.map { window.appName.caseInsensitiveCompare($0) == .orderedSame } ?? true) &&
                (windowTitle == nil || windowTitle == window.title)
        }
        guard found.count == 1 else {
            throw ToolArgumentError.invalid("Found \(found.count) exact visible window matches. No action taken. Use computer_list_windows filtered by app.")
        }
        return found[0].id
    }

    static func select(_ label: String, in snapshot: AccessibilitySnapshot, forInput: Bool) throws -> AccessibilityNode? {
        if forInput && (snapshot.isPartial || snapshot.nodes.count >= 500) {
            throw ToolArgumentError.invalid("Incomplete accessibility results. Inspect before acting.")
        }
        let wanted = normalized(label)
        let numeric = wanted.first?.isNumber == true && wanted.last?.isNumber == true &&
            wanted.allSatisfy { $0.isNumber || " ./,:".contains($0) }
        let matches = snapshot.nodes.filter { node in
            guard node.label.count < 500 else { return false }
            if normalized(node.label) == wanted { return true }
            // Static text often combines a heading and a right-hand value in
            // separate columns. Accept only the entire, delimited numeric
            // value for assertions. Never use a suffix to identify a control.
            guard !forInput, numeric, node.role == "AXStaticText",
                  let split = node.label.range(of: #"\t+| {2,}|:\s+"#, options: .regularExpression)
            else { return false }
            return normalized(String(node.label[split.upperBound...])) == wanted
        }
        guard matches.count <= 1 else { throw ToolArgumentError.invalid("Ambiguous label. No input for this step.") }
        guard let node = matches.first else { return nil }
        guard !forInput || node.enabled else { throw ToolArgumentError.invalid("Control disabled.") }
        return node
    }
}
