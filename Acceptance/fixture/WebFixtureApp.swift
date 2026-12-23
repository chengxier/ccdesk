import AppKit
import Foundation
import WebKit

final class Controller: NSObject, NSApplicationDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var webView: WKWebView!
    var order = "ORD-0000"

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let index = CommandLine.arguments.firstIndex(of: "--order"),
           CommandLine.arguments.count > index + 1 {
            order = CommandLine.arguments[index + 1]
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Web Fixture"
        window.center()
        let content = NSView(frame: window.contentView!.bounds)
        window.contentView = content

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "fixture")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 520, height: 420), configuration: config)
        content.addSubview(webView)
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <style>body{font:16px -apple-system;margin:24px}button{font-size:16px;padding:6px 14px}</style></head>
        <body>
          <h2>Order review</h2>
          <p>Order: <b id="order">\(order)</b></p>
          <p>Status: <b id="status">pending</b></p>
          <button id="done" onclick="markDone()">标记完成</button>
          <script>
            let clicks = 0;
            function markDone() {
              clicks += 1;
              document.getElementById('status').textContent = 'done';
              window.webkit.messageHandlers.fixture.postMessage({order: document.getElementById('order').textContent,
                                                                 status: 'done', clicks: clicks});
            }
          </script>
        </body></html>
        """
        webView.loadHTMLString(html, baseURL: URL(fileURLWithPath: "/tmp"))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        writeState(status: "pending", clicks: 0)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        writeState(status: body["status"] as? String ?? "", clicks: body["clicks"] as? Int ?? 0)
    }

    func writeState(status: String, clicks: Int) {
        let payload: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier,
                                      "window_number": window?.windowNumber ?? 0,
                                      "order": order, "status": status, "clicks": clicks]
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/cua-web-fixture.json"))
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let controller = Controller()
app.delegate = controller
app.run()
