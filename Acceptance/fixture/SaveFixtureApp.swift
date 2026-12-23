import AppKit
import Foundation

final class Controller: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    var window: NSWindow!
    var textView: NSTextView!
    var dir = NSTemporaryDirectory()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let index = CommandLine.arguments.firstIndex(of: "--dir"),
           CommandLine.arguments.count > index + 1 {
            dir = CommandLine.arguments[index + 1]
        }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Save Fixture"
        window.center()
        let content = NSView(frame: window.contentView!.bounds)
        window.contentView = content

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 70, width: 480, height: 260))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        textView = NSTextView(frame: scroll.bounds)
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.setAccessibilityLabel("Draft")
        textView.delegate = self
        scroll.documentView = textView
        content.addSubview(scroll)

        let save = NSButton(title: "Save", target: self, action: #selector(saveDraft))
        save.frame = NSRect(x: 20, y: 20, width: 100, height: 32)
        content.addSubview(save)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        writeState(path: nil)
    }

    func textDidChange(_ notification: Notification) {
        writeState(path: nil)
    }

    @objc func saveDraft() {
        let panel = NSSavePanel()
        panel.title = "Save draft"
        panel.directoryURL = URL(fileURLWithPath: dir)
        panel.nameFieldStringValue = "draft.txt"
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { self.writeState(path: nil); return }
            do {
                try self.textView.string.write(to: url, atomically: true, encoding: .utf8)
                self.writeState(path: url.path)
            } catch {
                self.writeState(path: "ERROR: \(error.localizedDescription)")
            }
        }
    }

    private func writeState(path: String?) {
        let payload: [String: Any] = [
            "pid": ProcessInfo.processInfo.processIdentifier,
            "window_number": window?.windowNumber ?? 0,
            "text": textView?.string ?? "",
            "dir": dir,
            "saved_path": path ?? "",
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/cua-save-fixture.json"))
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let controller = Controller()
app.delegate = controller
app.run()
