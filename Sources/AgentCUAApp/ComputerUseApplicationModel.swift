import AppKit
import AgentCUACore
import Combine
import Foundation

@MainActor
final class ComputerUseApplicationModel: ObservableObject {
    static let shared = ComputerUseApplicationModel()

    @Published private(set) var clients: [ClientDescriptor] = []
    @Published private(set) var pendingPairing: ClientPairing?
    @Published private(set) var port: UInt16 = 8765
    @Published private(set) var isServerRunning = false
    @Published private(set) var serverError: String?
    @Published private(set) var screenPermissionGranted = ScreenCapturePermission.isGranted()
    @Published private(set) var accessibilityPermissionGranted = AccessibilityReader.isPermissionGranted()
    @Published private(set) var performanceSummaries: [String: LatencySummary] = [:]
    @Published var showConnections = false
    @Published var showPermissions = false

    let pipPresentation: PIPPresentationModel
    let sessions: SessionManager
    let frameHub: FrameHub
    let actionEvents: ActionEventHub
    let clientRegistry: ClientRegistry
    let coordinator: ComputerUseCoordinator
    let mcpTools: ComputerTools
    let mcpConnections: MCPConnectionRegistry
    let mcpBootstrap: MCPBootstrap
    let performance: PerformanceRecorder

    private let tokenStore: FileTokenStore
    private var sessionObserver: Task<Void, Never>?
    private let previewSetup = PreviewSetupGate<PreviewResources>()
    private var previewCardsTask: Task<Void, Never>?
    private var targetNameTask: Task<Void, Never>?
    private var diagnosticsObserver: Task<Void, Never>?
    private var clientsLoaded = false
    private var starting = false
    private var didShutdown = false

    private struct PreviewResources {
        let session: AgentSession
        let frames: AsyncStream<FrameSnapshot>
        let actions: AsyncStream<ActionEvent>
    }

    lazy var pipWindow: PIPWindowController = PIPWindowController(
        presentation: pipPresentation,
        onSelect: { [weak self] selected in self?.selectPreviewWindow(selected) },
        onOpen: { [weak self] expected in self?.openPreviewWindow(expected) },
        onStop: { [weak self] in Task { await self?.stopActiveSession() } }
    )

    var endpoint: String { "http://127.0.0.1:\(port)/mcp" }

    private init() {
        let portValue = UserDefaults.standard.integer(forKey: "mcp.port")
        port = portValue > 0 && portValue <= Int(UInt16.max) ? UInt16(portValue) : 8765
        sessions = SessionManager()
        frameHub = FrameHub()
        actionEvents = ActionEventHub()
        performance = PerformanceRecorder()
        pipPresentation = PIPPresentationModel(performance: performance)
        tokenStore = FileTokenStore()
        clientRegistry = ClientRegistry(tokenStore: tokenStore, sessionManager: sessions)
        let accessibility = AccessibilityReader()
        let capture = WindowCapturePool(frameHub: frameHub, sessions: sessions, performance: performance)
        coordinator = ComputerUseCoordinator(
            sessions: sessions,
            clients: clientRegistry,
            frameHub: frameHub,
            accessibility: accessibility,
            actionEvents: actionEvents,
            capture: capture,
            performance: performance
        )
        mcpTools = ComputerTools(coordinator: coordinator)
        mcpConnections = MCPConnectionRegistry(clients: clientRegistry, tools: mcpTools)
        mcpBootstrap = MCPBootstrap()
    }

    func start() async {
        guard !isServerRunning, !didShutdown, !starting else { return }
        starting = true
        defer { starting = false }
        await coordinator.input.setForegroundGuard { [weak self] points in
            try self?.pipWindow.avoidForeground(points: points)
        }
        do {
            if !clientsLoaded {
                try await clientRegistry.load()
                clientsLoaded = true
                await refreshClients()
                observeSessions()
            }
            try await mcpBootstrap.start(port: port, registry: mcpConnections)
            isServerRunning = true
            serverError = nil
            observeDiagnostics()
        } catch {
            isServerRunning = false
            serverError = error.localizedDescription
        }
    }

    func changePort(_ requestedPort: Int) async {
        guard (1024...Int(UInt16.max)).contains(requestedPort) else {
            serverError = "Choose a port from 1024 to 65535."
            return
        }
        let newPort = UInt16(requestedPort)
        guard newPort != port else { return }
        await coordinator.stopActiveSession()
        await mcpConnections.shutdown()
        await mcpBootstrap.stop()
        port = newPort
        UserDefaults.standard.set(requestedPort, forKey: "mcp.port")
        isServerRunning = false
        do {
            if !clientsLoaded {
                try await clientRegistry.load()
                clientsLoaded = true
                await refreshClients()
                observeSessions()
            }
            try await mcpBootstrap.start(port: newPort, registry: mcpConnections)
            isServerRunning = true
            serverError = "MCP port changed. Update the endpoint in each paired agent’s settings."
            observeDiagnostics()
        } catch {
            serverError = error.localizedDescription
        }
    }

    func showPIP() {
        pipWindow.show(explicit: true)
    }

    func stopActiveSession() async {
        await coordinator.stopActiveSession()
    }

    func createPairing(name: String, scope: ClientScope) async throws -> ClientPairing {
        if !clientsLoaded { await start() }
        let result = try await clientRegistry.addClient(name: name, scope: scope)
        pendingPairing = result
        await refreshClients()
        return result
    }

    func clearPendingPairing() {
        pendingPairing = nil
    }

    func revoke(_ client: ClientDescriptor) async {
        await mcpConnections.shutdown(clientID: client.id)
        do {
            try await coordinator.revokeClient(clientID: client.id)
            await refreshClients()
        } catch {
            serverError = error.localizedDescription
        }
    }

    func refreshClients() async {
        do { clients = try await clientRegistry.listClients() }
        catch { serverError = error.localizedDescription }
    }

    func refreshPermissions() {
        screenPermissionGranted = ScreenCapturePermission.isGranted()
        accessibilityPermissionGranted = AccessibilityReader.isPermissionGranted()
    }

    func refreshPerformance() async {
        performanceSummaries = await coordinator.performanceSummaries()
    }

    func resetPerformance() async {
        await coordinator.resetPerformance()
        performanceSummaries = [:]
    }

    func requestScreenPermission() {
        _ = ScreenCapturePermission.request()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.refreshPermissions() }
    }

    func requestAccessibilityPermission() {
        _ = AccessibilityReader.requestPermission()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.refreshPermissions() }
    }

    func openPrivacySettings(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    func shutdown() async {
        guard !didShutdown else { return }
        didShutdown = true
        sessionObserver?.cancel()
        sessionObserver = nil
        previewSetup.cancel()
        previewCardsTask?.cancel()
        previewCardsTask = nil
        targetNameTask?.cancel()
        targetNameTask = nil
        diagnosticsObserver?.cancel()
        diagnosticsObserver = nil
        pipPresentation.disconnect()
        pipWindow.hide()
        await coordinator.stopActiveSession()
        await mcpConnections.shutdown()
        await mcpBootstrap.stop()
        isServerRunning = false
    }

    private func openPreviewWindow(_ expected: AgentSession) {
        Task { @MainActor [weak self] in
            guard let self, !self.didShutdown, self.pipPresentation.session == expected,
                  self.pipWindow.window?.isVisible == true else { return }
            do { try await self.coordinator.revealPreview(expected) }
            catch { self.pipPresentation.previewOpenFailed(error, in: expected) }
        }
    }

    private func selectPreviewWindow(_ target: CaptureTarget) {
        guard let previous = pipPresentation.beginTargetSwitch(to: target) else { return }
        Task { [weak self] in
            guard let self, !self.didShutdown else { return }
            do {
                guard await self.sessions.activeSession() == previous else { throw SessionError.notFound }
                _ = try await self.coordinator.switchTarget(sessionID: previous.id, clientID: previous.clientID,
                                                            target: target)
                // SessionManager publishes the same change for UI and MCP switches.
            } catch {
                self.pipPresentation.targetSwitchFailed(error, in: previous)
            }
        }
    }

    private func observeSessions() {
        guard sessionObserver == nil else { return }
        let sessionManager = sessions
        let frameHub = frameHub
        let actionEvents = actionEvents
        sessionObserver = Task { @MainActor [weak self] in
            let updates = await sessionManager.updates()
            for await session in updates {
                guard !Task.isCancelled, let self else { return }
                self.targetNameTask?.cancel()
                self.targetNameTask = nil
                self.previewCardsTask?.cancel()
                self.previewCardsTask = nil
                if session == nil || session?.leaseNonce != self.pipPresentation.session?.leaseNonce {
                    self.pipPresentation.disconnect()
                    self.pipWindow.hide()
                }
                guard let session else {
                    self.previewSetup.cancel()
                    continue
                }
                self.previewSetup.start {
                    guard !Task.isCancelled, await sessionManager.activeSession() == session else { return nil }
                    let frames = await frameHub.frames(sessionID: session.id)
                    let actions = await actionEvents.events(sessionID: session.id)
                    guard !Task.isCancelled, await sessionManager.activeSession() == session else { return nil }
                    return PreviewResources(session: session, frames: frames, actions: actions)
                } present: { [weak self] resources in
                    guard let self else { return }
                    self.pipPresentation.connect(session: resources.session,
                                                 frames: resources.frames, actions: resources.actions)
                    self.pipWindow.show()
                    let selected = resources.session
                    self.targetNameTask = Task { [weak self] in
                        let name = await Self.targetName(for: selected.target)
                        guard !Task.isCancelled else { return }
                        self?.pipPresentation.updateTargetName(name, sessionID: selected.id,
                                                               generation: selected.targetGeneration)
                    }
                    let coordinator = self.coordinator
                    self.previewCardsTask = Task { [weak self] in
                        while !Task.isCancelled {
                            let cards = await coordinator.windowPreviews(sessionID: selected.id)
                            guard !Task.isCancelled, await sessionManager.activeSession() == selected else { return }
                            await self?.pipPresentation.updateWindowCards(cards, for: selected)
                            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                        }
                    }
                }
            }
        }
    }

    private func observeDiagnostics() {
        guard diagnosticsObserver == nil else { return }
        diagnosticsObserver = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self {
                await self.refreshPerformance()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private static func targetName(for target: CaptureTarget) async -> String? {
        switch target {
        case .browserTab(let id): return "Web · \(id.prefix(5))"
        case .window(let id):
            do {
                let windows = try await TargetCatalog.windows()
                return windows.first(where: { $0.id == id }).map {
                    $0.title.isEmpty || $0.title == $0.appName ? $0.appName : "\($0.appName) · \($0.title)"
                }
            } catch { return nil }
        case .display(let id):
            do {
                let displays = try await TargetCatalog.displays()
                return displays.first(where: { $0.id == id }).map(\.name)
            } catch { return nil }
        }
    }
}
