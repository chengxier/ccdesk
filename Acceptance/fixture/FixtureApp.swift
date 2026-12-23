// Acceptance fixture: two same-titled windows in one process, each with a
// counter button, a text field and a canvas that only reacts to real clicks.
// Every state change is written to /tmp/cua-fixture-state.json by the app
// itself, so the judge reads the target's own record instead of the agent's
// AX view.
import AppKit
import Foundation

final class Panel: NSObject, NSTextFieldDelegate {
    let window: NSWindow
    let counterLabel = NSTextField(labelWithString: "counter 0")
    let canvasLabel = NSTextField(labelWithString: "canvas 0")
    let dragLabel = NSTextField(labelWithString: "drag 0")
    let tableLabel = NSTextField(labelWithString: "order alpha,beta,gamma")
    var order = ["alpha", "beta", "gamma"]
    let field = NSTextField(string: "")
    var counter = 0
    var canvas = 0
    var dragSuccess = 0

    init(title: String, origin: NSPoint) {
        window = NSWindow(contentRect: NSRect(x: origin.x, y: origin.y, width: 460, height: 300),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        window.title = title
        let content = NSView(frame: window.contentView!.bounds)
        window.contentView = content

        let button = NSButton(title: "点击计数", target: self, action: #selector(bump))
        button.frame = NSRect(x: 20, y: 240, width: 120, height: 32)
        content.addSubview(button)

        counterLabel.frame = NSRect(x: 160, y: 244, width: 160, height: 24)
        content.addSubview(counterLabel)

        field.frame = NSRect(x: 20, y: 200, width: 300, height: 24)
        field.placeholderString = "text"
        field.delegate = self
        content.addSubview(field)

        let canvas = CanvasView(owner: self)
        canvas.frame = NSRect(x: 20, y: 20, width: 420, height: 160)
        content.addSubview(canvas)

        canvasLabel.frame = NSRect(x: 300, y: 244, width: 140, height: 24)
        content.addSubview(canvasLabel)

        dragLabel.frame = NSRect(x: 300, y: 224, width: 140, height: 18)
        content.addSubview(dragLabel)

        let table = ReorderTable(owner: self)
        table.frame = NSRect(x: 330, y: 20, width: 110, height: 160)
        content.addSubview(table)

        tableLabel.frame = NSRect(x: 20, y: 180, width: 300, height: 18)
        content.addSubview(tableLabel)
        window.makeKeyAndOrderFront(nil)
    }

    func controlTextDidChange(_ notification: Notification) {
        FixtureState.write(panels: FixtureState.shared)
    }

    @objc func bump() {
        counter += 1
        counterLabel.stringValue = "counter \(counter)"
        FixtureState.write(panels: FixtureState.shared)
    }

    func canvasClicked() {
        canvas += 1
        canvasLabel.stringValue = "canvas \(canvas)"
        FixtureState.write(panels: FixtureState.shared)
    }

    func reorder(from source: Int, to destination: Int) {
        guard source != destination, order.indices.contains(source), order.indices.contains(destination) else { return }
        let item = order.remove(at: source)
        order.insert(item, at: destination)
        tableLabel.stringValue = "order " + order.joined(separator: ",")
        FixtureState.write(panels: FixtureState.shared)
    }

    func dragFinished(from start: NSPoint, to end: NSPoint, inside box: NSRect) {
        if box.contains(end) { dragSuccess += 1 }
        dragLabel.stringValue = "drag \(dragSuccess)"
        FixtureState.write(panels: FixtureState.shared)
    }
}

final class ReorderTable: NSView {
    weak var owner: Panel?
    private var pressedRow: Int?
    private let rowHeight: CGFloat = 28
    init(owner: Panel) { self.owner = owner; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    private func row(at point: NSPoint) -> Int? {
        guard point.x >= 0, point.x <= bounds.width, point.y >= 0, point.y <= bounds.height else { return nil }
        let index = Int((bounds.height - point.y) / rowHeight)
        return (owner?.order.indices.contains(index) ?? false) ? index : nil
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        let rows = owner?.order ?? []
        for (index, name) in rows.enumerated() {
            let rect = NSRect(x: 0, y: bounds.height - CGFloat(index + 1) * rowHeight, width: bounds.width, height: rowHeight)
            (index.isMultiple(of: 2) ? NSColor.controlBackgroundColor : NSColor.underPageBackgroundColor).setFill()
            rect.fill()
            (name as NSString).draw(at: NSPoint(x: 6, y: rect.minY + 7),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
        }
    }
    override func mouseDown(with event: NSEvent) {
        pressedRow = row(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        defer { pressedRow = nil }
        guard let source = pressedRow else { return }
        let point = convert(event.locationInWindow, from: nil)
        let destination = row(at: point) ?? max(0, (owner?.order.count ?? 1) - 1)
        owner?.reorder(from: source, to: destination)
        needsDisplay = true
    }
}

final class CanvasView: NSView {
    weak var owner: Panel?
    private var dragStart: NSPoint?
    private var dragCurrent: NSPoint?
    private let sourceRect = NSRect(x: 20, y: 40, width: 70, height: 70)
    private let targetRect = NSRect(x: 320, y: 40, width: 80, height: 70)
    init(owner: Panel) { self.owner = owner; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemTeal.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 12, yRadius: 12).fill()
        NSColor.systemOrange.setFill()
        NSBezierPath(roundedRect: sourceRect, xRadius: 8, yRadius: 8).fill()
        NSColor.systemYellow.setFill()
        NSBezierPath(roundedRect: targetRect, xRadius: 8, yRadius: 8).fill()
        if let dragStart, let dragCurrent {
            NSColor.white.setStroke()
            let path = NSBezierPath()
            path.move(to: dragStart)
            path.line(to: dragCurrent)
            path.lineWidth = 2
            path.stroke()
        }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // A press inside the source square starts a drag; anywhere else is a click.
        if sourceRect.contains(point) {
            dragStart = point
            dragCurrent = point
            needsDisplay = true
        } else {
            owner?.canvasClicked()
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragCurrent = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let start = dragStart else { return }
        let end = convert(event.locationInWindow, from: nil)
        dragStart = nil
        dragCurrent = nil
        needsDisplay = true
        owner?.dragFinished(from: start, to: end, inside: targetRect)
    }
}

enum FixtureState {
    static var shared: [Panel] = []
    static func write(panels: [Panel]) {
        let payload: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier,
            "updated_at": ISO8601DateFormatter().string(from: Date()),
            "windows": panels.map { panel in
                ["title": panel.window.title,
                 "window_number": panel.window.windowNumber,
                 "counter": panel.counter,
                 "canvas": panel.canvas,
                 "drag": panel.dragSuccess,
                 "order": panel.order,
                 "text": panel.field.stringValue]
            },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/cua-fixture-state.json"))
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
final class Delegate: NSObject, NSApplicationDelegate {
    var panels: [Panel] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        let first = Panel(title: "CUA Fixture", origin: NSPoint(x: 80, y: 200))
        let second = Panel(title: "CUA Fixture", origin: NSPoint(x: 300, y: 260))
        panels = [first, second]
        FixtureState.shared = panels
        FixtureState.write(panels: panels)
        NSApp.activate(ignoringOtherApps: true)
        first.window.makeKeyAndOrderFront(nil)
        // Keep the second window on top of the first: the T1 case is a target
        // covered by a sibling window of the same application.
        second.window.order(.above, relativeTo: first.window.windowNumber)
    }
}
let delegate = Delegate()
app.delegate = delegate
app.run()
