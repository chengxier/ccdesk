import AgentCUACore
import AppKit
import Combine
import SwiftUI

/// Neither panel needs keyboard focus, including while its buttons are clicked.
final class PassivePreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct DesktopPointerSample: Equatable, Sendable {
    let sessionID: String
    let generation: UInt64
    let target: CaptureTarget
    let bounds: ScreenRect
    let point: ScreenPoint
    let emittedAt: UInt64
    let gesture: PIPCursorGesture

    static let lifetime: UInt64 = 2_000_000_000

    func isCurrent(at time: UInt64) -> Bool {
        time >= emittedAt && time - emittedAt < Self.lifetime
    }

    /// WindowServer returns front-to-back order. A point covered by a sibling,
    /// sheet, popup, user window or our PiP should only be shown inside PiP.
    func canShow<Layer>(
        over entries: [Layer], excluding overlayID: UInt32,
        read: (Layer) -> (id: UInt32, bounds: CGRect, layer: Int, alpha: Double)
    ) -> Bool {
        guard case .window(let targetID) = target, bounds.contains(point) else { return false }
        let tip = CGPoint(x: point.x, y: point.y)
        for layer in entries {
            let entry = read(layer)
            guard entry.id != overlayID, entry.alpha > 0.01, entry.layer >= 0,
                  entry.bounds.contains(tip) else { continue }
            guard entry.id == targetID else { return false }
            // Do not leave an old cursor over the wrong control after a move.
            return abs(entry.bounds.minX - bounds.x) <= 1 && abs(entry.bounds.minY - bounds.y) <= 1 &&
                abs(entry.bounds.width - bounds.width) <= 1 && abs(entry.bounds.height - bounds.height) <= 1
        }
        return false
    }

    /// Quartz coordinates start at the upper left of the primary display, while
    /// AppKit uses the lower left. Other screens may have negative origins.
    func panelOrigin(primaryTop: CGFloat, tipInset: CGFloat) -> CGPoint {
        CGPoint(x: point.x - tipInset, y: primaryTop - point.y - tipInset)
    }
}

/// This is a click-through 40 pt image. It never posts input or changes the
/// system cursor. An independent window capture does not include this panel.
@MainActor
final class DesktopPointerOverlay {
    private var panel: PassivePreviewPanel?
    private var view: NSHostingView<DesktopPointerGlyph>?
    private var observation: AnyCancellable?
    private var refreshTask: Task<Void, Never>?
    private var version: UInt64 = 0
    private var sample: DesktopPointerSample?
    private var hidden = true
    private static let side: CGFloat = 40

    init(presentation: PIPPresentationModel) {
        observation = presentation.$desktopPointer.combineLatest(presentation.$showsDesktopPointer)
            .map { $1 ? $0 : nil }
            .removeDuplicates()
            .sink { [weak self] sample in
                self?.sample = sample
                self?.refresh()
            }
    }

    func setHidden(_ hidden: Bool) {
        guard self.hidden != hidden else { return }
        self.hidden = hidden
        refresh()
    }

    private func refresh() {
        version &+= 1
        let expected = version
        refreshTask?.cancel()
        guard !hidden, let sample, case .window = sample.target,
              sample.isCurrent(at: DispatchTime.now().uptimeNanoseconds) else {
            panel?.orderOut(nil)
            return
        }
        let panel = getPanel()
        let overlayID = UInt32(truncatingIfNeeded: panel.windowNumber)
        // On macOS the Dock may publish a screen-sized transparent tracking
        // surface above every application. Ignore only this specific surface
        // inside the usable screen area. Menus, popovers and real Dock tiles
        // must still suppress the pointer.
        let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let location = CGPoint(x: sample.point.x, y: primaryTop - sample.point.y)
        let display = NSScreen.screens.first(where: { $0.visibleFrame.contains(location) })?.frame
        let dockLayer = CGWindowLevelForKey(.dockWindow)
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, sample.isCurrent(at: DispatchTime.now().uptimeNanoseconds) {
                let visible = await Task.detached(priority: .userInitiated) {
                    let layers = WindowStackProbe.entries().filter { entry in
                        guard entry.ownerPID == dock, entry.layer == dockLayer, let display else { return true }
                        return entry.bounds.width < display.width - 1 || entry.bounds.height < display.height - 1
                    }
                    return sample.canShow(over: layers, excluding: overlayID) {
                        ($0.windowID, $0.bounds, $0.layer, $0.alpha)
                    }
                }.value
                guard let self, !Task.isCancelled, self.version == expected else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                if visible, sample.isCurrent(at: now), let primary = NSScreen.screens.first {
                    let origin = sample.panelOrigin(primaryTop: primary.frame.maxY, tipInset: Self.side / 2)
                    if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
                    let glyph = DesktopPointerGlyph(gesture: sample.gesture, pulse: now - sample.emittedAt < 350_000_000)
                    if self.view?.rootView != glyph { self.view?.rootView = glyph }
                    if !panel.isVisible { panel.orderFrontRegardless() }
                } else if panel.isVisible {
                    panel.orderOut(nil)
                }
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            }
            if self?.version == expected { panel.orderOut(nil) }
        }
    }

    private func getPanel() -> PassivePreviewPanel {
        if let panel { return panel }
        let panel = PassivePreviewPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.side, height: Self.side),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.title = "Computer Use Pointer"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        let view = NSHostingView(rootView: DesktopPointerGlyph(gesture: .idle, pulse: false))
        view.sizingOptions = []
        panel.contentView = view
        self.panel = panel
        self.view = view
        return panel
    }
}

private struct DesktopPointerGlyph: View, Equatable {
    let gesture: PIPCursorGesture
    let pulse: Bool

    var body: some View {
        ZStack {
            if pulse && [.singleClick, .doubleClick, .rightClick, .dragging].contains(gesture) {
                Circle().stroke(gesture == .rightClick ? .orange : .cyan, lineWidth: 1.5)
                    .frame(width: 23, height: 23)
            }
            RadialGradient(colors: [Color(red: 0.34, green: 0.13, blue: 0.07).opacity(0.38),
                                    .orange.opacity(0.11), .clear], center: .center, startRadius: 1, endRadius: 20)
            let size = CGSize(width: 17 * CodexAgentCursorShape.aspectRatio, height: 17)
            CodexAgentCursorShape()
                .fill(LinearGradient(colors: [.white.opacity(0.68), .gray.opacity(0.48), .white.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(CodexAgentCursorShape().stroke(.white, lineWidth: 1.1))
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(0.48), radius: 2.5, x: 0.3, y: 0.8)
                .position(CodexAgentCursorShape.centerPosition(forTip: CGPoint(x: 20, y: 20), size: size))
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }
}
