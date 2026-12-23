import Foundation

enum SessionWidget {
    static let uri = "ui://computer-use/session-v1.html"
    static let mime = "text/html;profile=mcp-app"

    static var descriptor: [String: Any] {
        ["uri": uri, "name": "Computer Use", "mimeType": mime,
         "description": "Read a single preview of the current window or end the current session."]
    }

    static func load() throws -> [String: Any] {
        // The signed app carries a sealed copy in Contents/Resources. SwiftPM
        // tests and non-bundled executables use their resource bundle.
        let url: URL?
        if Bundle.main.bundleURL.pathExtension.lowercased() == "app" {
            url = Bundle.main.url(forResource: "session-widget", withExtension: "html")
        } else {
            url = Bundle.module.url(forResource: "session-widget", withExtension: "html")
        }
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let text = try String(contentsOf: url, encoding: .utf8)
        return ["uri": uri, "mimeType": mime, "text": text,
                "_meta": ["ui": ["csp": ["connectDomains": [String](), "resourceDomains": [String]()]]]]
    }
}
