import Foundation

public struct AccessibilityNode: Codable, Equatable, Sendable, Identifiable {
    public let elementRef: String
    public let role: String
    public let label: String
    public let bounds: ScreenRect
    public let enabled: Bool
    /// Owning application of this element.
    ///
    /// A display-scoped session can contain elements from every visible
    /// application. Without this field a caller sees one flat list of controls
    /// and cannot tell whose control it is looking at, so it reads (and then
    /// clicks) whatever application happens to be frontmost.
    public let appName: String
    /// Title of the window the element was collected from, when known.
    public let windowTitle: String?
    /// Whether `appName` was the frontmost application at capture time.
    public let isFrontmostApp: Bool
    public let secondaryActions: [String]?

    public var id: String { elementRef }

    public init(
        elementRef: String,
        role: String,
        label: String,
        bounds: ScreenRect,
        enabled: Bool,
        appName: String = "",
        windowTitle: String? = nil,
        isFrontmostApp: Bool = false,
        secondaryActions: [String]? = nil
    ) {
        self.elementRef = elementRef
        self.role = role
        self.label = label
        self.bounds = bounds
        self.enabled = enabled
        self.appName = appName
        self.windowTitle = windowTitle
        self.isFrontmostApp = isFrontmostApp
        self.secondaryActions = secondaryActions
    }
}
