import AppKit
import AgentCUACore
import SwiftUI

private enum AppSection: String, CaseIterable, Identifiable {
    case sessions, connections, permissions, diagnostics
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .sessions: "rectangle.on.rectangle"
        case .connections: "point.3.connected.trianglepath.dotted"
        case .permissions: "hand.raised"
        case .diagnostics: "waveform.path"
        }
    }
}

struct MainWindow: View {
    @ObservedObject var model: ComputerUseApplicationModel
    @State private var selection: AppSection? = .sessions

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(AppSection.allCases) { section in
                    Label(section.title, systemImage: section.symbol).tag(section)
                }
            }
            .navigationTitle("Computer Use")
            .listStyle(.sidebar)
            .frame(minWidth: 185)
        } detail: {
            Group {
                switch selection ?? .sessions {
                case .sessions: SessionDashboardView(model: model, presentation: model.pipPresentation)
                case .connections: ConnectionSetupView(model: model)
                case .permissions: PermissionStatusView(model: model)
                case .diagnostics: DiagnosticsView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                HStack(spacing: 7) {
                    Circle().fill(model.isServerRunning ? .green : .orange).frame(width: 7, height: 7)
                    Text(model.isServerRunning ? "MCP Ready" : "MCP Offline")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task { model.refreshPermissions() }
        .onChange(of: model.showConnections) { requested in
            if requested {
                selection = .connections
                model.showConnections = false
            }
        }
        .onChange(of: model.showPermissions) { requested in
            if requested {
                selection = .permissions
                model.showPermissions = false
            }
        }
    }
}

private struct SessionDashboardView: View {
    @ObservedObject var model: ComputerUseApplicationModel

    @ObservedObject var presentation: PIPPresentationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Computer Use").font(.system(size: 28, weight: .bold, design: .rounded))
                    Text("One shared Mac desktop for all your agents.").foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.showPIP() } label: { Label("Open live preview", systemImage: "pip") }
                    .buttonStyle(.bordered)
            }

            if let session = presentation.session {
                HStack(spacing: 14) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 22)).foregroundStyle(.green)
                        .frame(width: 48, height: 48)
                        .background(.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(presentation.hostLabel) is using this Mac").font(.headline)
                        Text(session.title).foregroundStyle(.secondary)
                        Text("\(model.pipPresentation.stateLabel)  ·  \(model.pipPresentation.targetLabel)")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    Button(role: .destructive) { Task { await model.stopActiveSession() } } label: {
                        Label("Stop control", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                .padding(18)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary, lineWidth: 1))
            } else {
                VStack(spacing: 11) {
                    Image(systemName: "display.and.arrow.down").font(.system(size: 38, weight: .light)).foregroundStyle(.secondary)
                    Text("Waiting for an agent").font(.title2.weight(.semibold))
                    Text("Pair an agent, then ask it to open a computer-use session. Its screen, actions, and virtual pointer will appear in the floating preview.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 460)
                    Button("Set up an agent") { model.showConnections = true }
                        .buttonStyle(.borderedProminent).padding(.top, 3)
                }
                .frame(maxWidth: .infinity, minHeight: 240)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary, lineWidth: 1))
            }

            HStack(spacing: 14) {
                StatusTile(title: "Connected agents", value: "\(model.clients.count)", symbol: "person.2")
                StatusTile(title: "Desktop sessions", value: model.pipPresentation.session == nil ? "Idle" : "1 active", symbol: "macwindow")
                StatusTile(title: "MCP endpoint", value: model.isServerRunning ? "127.0.0.1:\(model.port)" : "Offline", symbol: "point.3.connected.trianglepath.dotted")
            }

            if let error = model.serverError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct StatusTile: View {
    let title: String
    let value: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).lineLimit(1)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
        .padding(16)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary, lineWidth: 1))
    }
}

private struct ConnectionSetupView: View {
    @ObservedObject var model: ComputerUseApplicationModel
    @State private var agentName = ""
    @State private var scope: ClientScope = .control
    @State private var profile: HostProfile = .hermes
    @State private var error: String?
    @State private var copied = false
    @State private var portText = "8765"

    private var setupGuide: HostSetupGuide? {
        guard let pairing = model.pendingPairing else { return nil }
        return HostSetupGuideFactory.make(profile: profile, endpoint: model.endpoint, bearerToken: pairing.bearerToken)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Agent connections").font(.system(size: 26, weight: .bold, design: .rounded))
                    Text("Create one revocable token per agent, then add the local MCP endpoint in that agent’s supported settings.")
                        .foregroundStyle(.secondary)
                }
                Button("Check macOS permissions") { model.showPermissions = true }
                    .buttonStyle(.bordered)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Local MCP endpoint").font(.headline)
                    HStack {
                        Label(model.isServerRunning ? "Running on this Mac" : "Not running", systemImage: model.isServerRunning ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(model.isServerRunning ? .green : .orange)
                        Spacer()
                        Text(model.endpoint).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        TextField("Port", text: $portText).frame(width: 82).textFieldStyle(.roundedBorder)
                        Button("Apply port") {
                            guard let value = Int(portText) else { error = "Port must be a number."; return }
                            Task { await model.changePort(value) }
                        }
                        .buttonStyle(.bordered)
                    }
                    Text("If another app is using the port, choose 1024–65535. Changing it closes the current session; update the saved MCP URL in every connected agent.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(18).background(.background, in: RoundedRectangle(cornerRadius: 14))
                .onAppear { portText = String(model.port) }
                VStack(alignment: .leading, spacing: 14) {
                    Text("Pair an agent").font(.headline)
                    HStack(spacing: 12) {
                        TextField("Agent name (Hermes, DSH…)", text: $agentName).textFieldStyle(.roundedBorder)
                        Picker("Access", selection: $scope) {
                            Text("Observe only").tag(ClientScope.observe)
                            Text("Allow control").tag(ClientScope.control)
                        }
                        .frame(width: 180)
                        Button("Create token") { createPairing() }
                            .buttonStyle(.borderedProminent)
                            .disabled(agentName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text("Only one agent can own the desktop at a time. Observe-only agents can view screenshots but cannot send input.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(18).background(.background, in: RoundedRectangle(cornerRadius: 14))

                if let pairing = model.pendingPairing, let setupGuide {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Token created for \(pairing.client.name)", systemImage: "checkmark.seal.fill")
                            .font(.headline).foregroundStyle(.green)
                        Text("Only the SHA-256 digest is stored in a private local file. Copy the profile-specific entry now; keep the bearer token private.")
                            .font(.callout).foregroundStyle(.secondary)
                        Picker("Agent", selection: $profile) {
                            ForEach(HostProfile.allCases) { item in Text(item.title).tag(item) }
                        }
                        .pickerStyle(.segmented)
                        Text(setupGuide.configText)
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(setupGuide.steps.enumerated()), id: \.offset) { index, step in
                                Text("\(index + 1). \(step)").font(.caption).foregroundStyle(.secondary)
                            }
                            Link("Open \(profile.title) setup documentation", destination: setupGuide.documentationURL)
                                .font(.caption).padding(.top, 3)
                        }
                        HStack {
                            Text("Endpoint: \(model.endpoint)").font(.caption.monospaced()).foregroundStyle(.secondary)
                            Spacer()
                            Button("Hide setup") {
                                model.clearPendingPairing()
                                copied = false
                            }
                            .buttonStyle(.bordered)
                            Button(copied ? "Copied" : "Copy setup entry") { copySetupEntry() }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(18).background(.green.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                    .onChange(of: profile) { _ in copied = false }
                }

                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Paired agents").font(.headline)
                    if model.clients.isEmpty {
                        Text("No agents paired yet.").foregroundStyle(.secondary).padding(.vertical, 8)
                    } else {
                        ForEach(model.clients) { client in
                            HStack(spacing: 12) {
                                Image(systemName: "person.crop.circle").font(.title2).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(client.name).font(.system(size: 13, weight: .semibold))
                                    Text(client.scope == .control ? "Can observe and control" : "Observe only")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Revoke access", role: .destructive) { Task { await model.revoke(client) } }
                                    .buttonStyle(.borderless)
                            }
                            .padding(.vertical, 8)
                            Divider()
                        }
                    }
                }
                Spacer(minLength: 20)
            }
            .padding(28)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func createPairing() {
        let name = agentName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                _ = try await model.createPairing(name: name, scope: scope)
                agentName = ""
                error = nil
                copied = false
            } catch { self.error = error.localizedDescription }
        }
    }

    private func copySetupEntry() {
        guard let setupGuide else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(setupGuide.configText, forType: .string)
        copied = true
    }
}

private struct PermissionStatusView: View {
    @ObservedObject var model: ComputerUseApplicationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Permissions").font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Computer Use requests these macOS permissions only when you choose to enable them.")
                    .foregroundStyle(.secondary)
            }
            PermissionRow(title: "Screen Recording", detail: "Read the selected display or agent window and stream it to the live preview.",
                          granted: model.screenPermissionGranted, actionTitle: "Request access", action: model.requestScreenPermission,
                          openSettings: { model.openPrivacySettings("Privacy_ScreenCapture") })
            PermissionRow(title: "Accessibility", detail: "Read labeled controls and send mouse or keyboard input when an agent has control access.",
                          granted: model.accessibilityPermissionGranted, actionTitle: "Request access", action: model.requestAccessibilityPermission,
                          openSettings: { model.openPrivacySettings("Privacy_Accessibility") })
            Spacer()
        }
        .padding(28).background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.refreshPermissions() }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let actionTitle: String
    let action: () -> Void
    let openSettings: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: granted ? "checkmark.shield.fill" : "hand.raised.slash")
                .font(.title2).foregroundStyle(granted ? .green : .orange).frame(width: 28)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(title).font(.headline)
                    Text(granted ? "Enabled" : "Not enabled")
                        .font(.caption.weight(.medium)).foregroundStyle(granted ? .green : .orange)
                }
                Text(detail).font(.callout).foregroundStyle(.secondary)
                if !granted {
                    HStack {
                        Button(actionTitle, action: action).buttonStyle(.bordered)
                        Button("Open System Settings", action: openSettings).buttonStyle(.link)
                    }
                    .padding(.top, 4)
                }
            }
            Spacer()
        }
        .padding(18).background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary, lineWidth: 1))
    }
}

private struct DiagnosticsView: View {
    @ObservedObject var model: ComputerUseApplicationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Diagnostics").font(.system(size: 26, weight: .bold, design: .rounded))
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                GridRow { Text("Local MCP").foregroundStyle(.secondary); Text(model.isServerRunning ? "Running" : "Unavailable") }
                GridRow { Text("Endpoint").foregroundStyle(.secondary); Text(model.endpoint).font(.system(.body, design: .monospaced)) }
                GridRow { Text("Screen Recording").foregroundStyle(.secondary); Text(model.screenPermissionGranted ? "Granted" : "Not granted") }
                GridRow { Text("Accessibility").foregroundStyle(.secondary); Text(model.accessibilityPermissionGranted ? "Granted" : "Not granted") }
                GridRow { Text("Active session").foregroundStyle(.secondary); Text(model.pipPresentation.session?.title ?? "None") }
                if let error = model.serverError {
                    GridRow { Text("Server error").foregroundStyle(.secondary); Text(error).foregroundStyle(.orange) }
                }
            }
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))

            GroupBox {
                VStack(spacing: 10) {
                    MetricRow(title: "Native input path", summary: model.performanceSummaries["input_dispatch"])
                    MetricRow(title: "Frame age at action", summary: model.performanceSummaries["frame_age_at_action"])
                    MetricRow(title: "MCP action tool", summary: model.performanceSummaries["mcp.computer_action"])
                    MetricRow(title: "MCP screenshot tool", summary: model.performanceSummaries["mcp.computer_screenshot"])
                    MetricRow(title: "Screen capture start", summary: model.performanceSummaries["capture_start"])
                    MetricRow(title: "Capture callback → encode start", summary: model.performanceSummaries["capture_encode_queue_delay"])
                    MetricRow(title: "Image conversion + JPEG encode", summary: model.performanceSummaries["capture_encode"])
                    MetricRow(title: "Frame publish to session", summary: model.performanceSummaries["capture_frame_publish"])
                    MetricRow(title: "Capture timestamp → frame available", summary: model.performanceSummaries["capture_source_to_frame_available"])
                    MetricRow(title: "Action event → next frame capture", summary: model.performanceSummaries["action_event_to_frame_capture"])
                    MetricRow(title: "Action event → PIP model update", summary: model.performanceSummaries["action_event_to_pip_model_update"])
                    MetricRow(title: "PIP decoded frame update rate", value: model.pipPresentation.previewUpdatesPerSecond > 0 ? "\(Int(model.pipPresentation.previewUpdatesPerSecond.rounded())) frames/s" : "No stream frames yet")
                }
                .padding(.vertical, 4)
            } label: {
                HStack {
                    Text("Local performance")
                    Spacer()
                    Button("Reset samples") { Task { await model.resetPerformance() } }
                        .buttonStyle(.link)
                }
            }
            Text("Frame update rate counts decoded images delivered to the PIP model; it does not measure SwiftUI painting or WindowServer presentation. Action timing runs from the action event timestamp to the next later screen capture timestamp. Neither metric includes Agent reasoning or provider time. Sample history is kept in memory only.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(28).background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.refreshPermissions() }
    }
}

private struct MetricRow: View {
    let title: String
    var summary: LatencySummary? = nil
    var value: String? = nil

    private var formattedValue: String {
        if let value { return value }
        guard let summary, summary.count > 0, let p50 = summary.p50, let p95 = summary.p95 else { return "No samples yet" }
        return String(format: "p50 %.1f ms  ·  p95 %.1f ms  ·  n=%d  ·  fail=%d",
                      p50, p95, summary.count, summary.failureCount)
    }

    var body: some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(formattedValue).font(.system(.caption, design: .monospaced)).monospacedDigit()
        }
    }
}
