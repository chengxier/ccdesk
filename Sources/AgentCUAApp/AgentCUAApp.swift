import AppKit
import SwiftUI

@main
struct AgentCUAApp: App {
    @NSApplicationDelegateAdaptor(AgentCUAAppDelegate.self) private var appDelegate
    @StateObject private var model = ComputerUseApplicationModel.shared

    var body: some Scene {
        WindowGroup("Computer Use", id: "main") {
            MainScene(model: model, appDelegate: appDelegate)
                .frame(minWidth: 800, minHeight: 560)
                .task { await model.start() }
        }
        .defaultSize(width: 1040, height: 700)
        .commands {
            CommandGroup(after: .windowArrangement) {
                Button("Show Live Picture-in-Picture") { model.showPIP() }
                    .keyboardShortcut("p", modifiers: [.command, .option])
            }
        }
    }
}

private struct MainScene: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var model: ComputerUseApplicationModel
    let appDelegate: AgentCUAAppDelegate

    var body: some View {
        MainWindow(model: model)
            .onAppear {
                appDelegate.reopenMainWindow = { openWindow(id: "main") }
            }
    }
}

final class AgentCUAAppDelegate: NSObject, NSApplicationDelegate {
    var reopenMainWindow: (() -> Void)?
    private var isPreparingToTerminate = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard CommandLine.arguments.contains("--background") else { return }
        Task { @MainActor in
            await ComputerUseApplicationModel.shared.start()
            guard !NSApp.isActive else { return }
            for main in NSApp.windows where !(main is NSPanel) && main.title == "Computer Use" {
                main.orderOut(nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard sender.isActive else { return false }
        // A floating preview may still be visible when the main window is closed.
        if let main = sender.windows.first(where: { !($0 is NSPanel) && $0.title == "Computer Use" }) {
            main.deminiaturize(nil)
            main.makeKeyAndOrderFront(nil)
        } else {
            reopenMainWindow?()
        }
        return false
    }


    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isPreparingToTerminate else { return .terminateNow }
        isPreparingToTerminate = true
        Task { @MainActor in
            await ComputerUseApplicationModel.shared.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
