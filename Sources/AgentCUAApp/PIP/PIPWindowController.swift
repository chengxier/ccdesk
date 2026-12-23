import AgentCUACore
import AppKit
import Combine
import QuartzCore
import SwiftUI

private final class PreviewHostingView: NSHostingView<LivePIPView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }
}

@MainActor
final class PIPWindowController: NSWindowController, NSWindowDelegate {
    private static let frameDefaultsKey = "com.zhangcheng.AgentCUA.livePIPFrame.v3"
    private static let scaleDefaultsKey = "com.zhangcheng.AgentCUA.livePIPStackScale.v1"

    private let presentation: PIPPresentationModel
    private let pointerOverlay: DesktopPointerOverlay
    private var collapseObserver: AnyCancellable?
    private var subscriptions: [AnyCancellable] = []
    private var hiddenSessionID: String?
    private var inspectedSessionID: String?
    private var expandedSize: NSSize = NSSize(width: 560, height: 358)
    private var userScale: CGFloat
    private var lastLayout: PreviewStackLayout?
    private var wasEnlarged = false
    private var isAdjustingFrame = false
    private var isAnimatingFrame = false
    private var userIsResizing = false
    private var dockFrame: (() -> Void)?
    private var stopDockClock: (() -> Void)?
    private var savePositionTask: Task<Void, Never>?
    private var resizeAnimationGeneration = 0
    private var workspaceObservers: [NSObjectProtocol] = []

    init(presentation: PIPPresentationModel, onSelect: @escaping (CaptureTarget) -> Void = { _ in },
         onOpen: @escaping (AgentSession) -> Void = { _ in },
         onStop: @escaping () -> Void) {
        self.presentation = presentation
        pointerOverlay = DesktopPointerOverlay(presentation: presentation)
        let scale = UserDefaults.standard.double(forKey: Self.scaleDefaultsKey)
        userScale = scale.isFinite && scale >= 0.75 && scale <= 4 ? min(2, scale) : 1
        presentation.baseCardScale = userScale
        let rect = Self.restoredFrame() ?? Self.initialFrame()
        if Self.restoredFrame() != nil {
            presentation.corner = PreviewCorner.nearest(frame: rect, visible: Self.visibleFrame(), velocity: .zero)
        }
        let panel = PassivePreviewPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Computer Use"
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.minSize = NSSize(width: PIPPlacement.minimumWidth, height: PIPPlacement.collapsedHeight)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // The system shadow traces a stale opaque outline around an
        // irregular window stack. Give each image its own soft shadow.
        panel.hasShadow = false
        panel.maxSize = PIPPlacement.maximumSize(on: Self.visibleFrame())
        super.init(window: panel)
        let hostingView = PreviewHostingView(rootView: LivePIPView(
            model: presentation,
            onStop: onStop,
            onHide: { [weak self] in
                self?.hideForCurrentSession()
            },
            onSelect: onSelect, onOpen: onOpen,
            onDragStart: { [weak self] in self?.cancelDock() },
            onDock: { [weak self] drag in self?.dock(drag) }
        ))
        hostingView.sizingOptions = []
        panel.contentView = hostingView
        panel.delegate = self
        expandedSize = panel.frame.size
        collapseObserver = presentation.$isCollapsed
            .removeDuplicates()
            .sink { [weak self] collapsed in
                DispatchQueue.main.async { self?.resizeForCollapse(collapsed) }
            }
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [NSWorkspace.didActivateApplicationNotification,
                                          NSWorkspace.didDeactivateApplicationNotification,
                                          NSWorkspace.didHideApplicationNotification,
                                          NSWorkspace.didUnhideApplicationNotification,
                                          NSWorkspace.activeSpaceDidChangeNotification]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.applyActivationPolicy() }
            }
            workspaceObservers.append(token)
        }
        presentation.$isPinned
            .removeDuplicates()
            .sink { [weak self] pinned in self?.applyActivationPolicy(pinned: pinned) }
            .store(in: &subscriptions)
        presentation.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self, !self.presentation.isCollapsed, self.presentation.session != nil else { return }
                let layout = self.presentation.stackLayout
                guard layout != self.lastLayout || self.wasEnlarged != self.presentation.isEnlarged else { return }
                self.adaptFrame(animated: self.window?.isVisible == true && self.lastLayout != nil)
            }
            .store(in: &subscriptions)
    }

    required init?(coder: NSCoder) { nil }

    func show(explicit: Bool = false) {
        if explicit {
            hiddenSessionID = nil
            inspectedSessionID = presentation.session?.id
        }
        guard let window else { return }
        constrainFrame(of: window, save: false)
        if !presentation.isCollapsed && (!window.isVisible || lastLayout == nil) { adaptFrame(animated: false) }
        applyActivationPolicy(forceFront: true)
    }

    func avoidForeground(points: [ScreenPoint]) throws {
        guard let window, window.isVisible, let primary = NSScreen.screens.first else { return }
        let path = points.map { CGPoint(x: $0.x, y: primary.frame.maxY - $0.y) }
        guard let next = PIPPlacement.clearing(path, frame: window.frame, in: Self.visibleFrame(for: window)) else {
            throw InputControllerError.targetWindowObstructed
        }
        guard next != window.frame else { return }
        isAdjustingFrame = true
        defer { isAdjustingFrame = false }
        window.setFrame(next, display: true)
    }

    func hide() {
        cancelDock()
        lastLayout = nil
        pointerOverlay.setHidden(true)
        window?.orderOut(nil)
    }

    /// Surface the preview only while the agent's own application is in front.
    ///
    /// The panel is a floating window that joins every Space, so once the user
    /// switches to another application it stops being a preview and becomes an
    /// obstruction. `isPinned` (the pin button) keeps the old always-on-top
    /// behaviour for anyone who wants to watch while working elsewhere.
    private func applyActivationPolicy(forceFront: Bool = false, pinned: Bool? = nil) {
        guard let window else { return }
        guard let session = presentation.session, hiddenSessionID != session.id else {
            hide()
            return
        }
        let inspecting = inspectedSessionID == session.id && NSApp.isActive
        if !inspecting { inspectedSessionID = nil }
        if (pinned ?? presentation.isPinned) || inspecting || Self.isAgentHostFrontmost(for: session) {
            pointerOverlay.setHidden(false)
            if !window.isVisible || forceFront { window.orderFrontRegardless() }
        } else {
            hide()
        }
    }

    /// The preview follows the application that actually opened the connection,
    /// resolved from the peer socket when the session started. Fall back to the
    /// pairing name only for sessions created before that information existed.
    static func isAgentHostFrontmost(for session: AgentSession?) -> Bool {
        guard let session, let front = NSWorkspace.shared.frontmostApplication else { return false }
        if let host = session.host {
            return matches(front, host: host)
        }
        return isLegacyClientFrontmost(clientName: session.clientName)
    }

    private static func matches(_ front: NSRunningApplication, host: HostApplication) -> Bool {
        if let bundleID = host.bundleID { return bundleID == front.bundleIdentifier }
        // A client may run in a helper process inside the app bundle, so compare
        // the enclosing application rather than the executable.
        if let hostPath = host.bundlePath,
           let frontPath = front.bundleURL?.path,
           let hostRoot = appBundlePath(of: hostPath),
           let frontRoot = appBundlePath(of: frontPath) {
            return hostRoot == frontRoot
        }
        // No bundle information: the client told us its name at initialize.
        if let name = host.name, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            return isLegacyClientFrontmost(clientName: name)
        }
        return false
    }

    private static func appBundlePath(of path: String) -> String? {
        guard let range = path.range(of: ".app") else { return nil }
        return String(path[..<range.upperBound])
    }

    static func isLegacyClientFrontmost(clientName: String,
                                        frontmostName: String? = NSWorkspace.shared.frontmostApplication?.localizedName,
                                        frontmostBundleID: String? = NSWorkspace.shared.frontmostApplication?.bundleIdentifier) -> Bool {
        guard frontmostName != nil || frontmostBundleID != nil else { return false }
        let client = normalized(clientName)
        guard !client.isEmpty else { return false }
        if let identifiers = clientBundles[client], let frontmostBundleID {
            return identifiers.contains(frontmostBundleID.lowercased())
        }
        let name = normalized(frontmostName ?? "")
        if clientName.lowercased() == frontmostBundleID?.lowercased() { return true }
        if let aliases = hostAliases[client] { return aliases.contains(name) }
        return !genericTokens.contains(client) && client == name
    }

    private static let clientBundles: [String: Set<String>] = [
        "hermes": ["com.nousresearch.hermes"], "hermesagent": ["com.nousresearch.hermes"],
        "claude": ["com.anthropic.claudefordesktop"], "claudecode": ["com.anthropic.claudefordesktop"],
        "antigravity": ["com.google.antigravity"], "antigravityclient": ["com.google.antigravity"]
    ]

    private static let genericTokens: Set<String> = ["agent", "cli", "app", "code", "desktop", "client", "mcp", "server"]

    private static func normalized(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Fallback for sessions that predate host resolution. Deliberately narrow:
    /// matching "terminal" or "code" made the panel appear over any terminal
    /// window, which is exactly the false positive this replaces.
    private static let hostAliases: [String: [String]] = [
        "hermes": ["hermes"],
        "hermesagent": ["hermes"],
        "codex": ["codex", "chatgpt"],
        "claudecode": ["claude"],
        "claudecodeviaccswitch": ["claude", "ccswitch"],
        "claudecodeccswitch": ["claude", "ccswitch"],
        "ccswitch": ["ccswitch"],
        "deepseekharness": ["deepseekharness", "dsh"],
        "dsh": ["deepseekharness", "dsh"],
        "antigravity": ["antigravity"], "antigravityclient": ["antigravity"],
        "gemini": ["gemini"],
    ]

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideForCurrentSession()
        return false
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        if isAdjustingFrame || isAnimatingFrame { return frameSize }
        let visible = Self.visibleFrame(for: sender)
        if presentation.isCollapsed {
            let maxW = PIPPlacement.maximumSize(on: visible).width
            return NSSize(width: min(max(frameSize.width, PIPPlacement.minimumWidth), maxW),
                          height: PIPPlacement.collapsedHeight)
        }
        let layout = presentation.stackLayout
        let inset = PreviewStackLayout.margin * 2
        let fit = PIPPlacement.aspectLockedSize(
            from: CGSize(width: sender.frame.width - inset, height: sender.frame.height - inset),
            proposed: CGSize(width: frameSize.width - inset, height: frameSize.height - inset),
            aspectRatio: layout.size.width / layout.size.height, in: visible.insetBy(dx: inset / 2, dy: inset / 2))
        return CGSize(width: fit.width + inset, height: fit.height + inset)
    }

    func windowDidResize(_ notification: Notification) {
        guard !isAdjustingFrame, !isAnimatingFrame, let window else { return }
        constrainFrame(of: window, save: true)
        if window.inLiveResize { savePositionTask?.cancel() }
    }

    // AppKit also emits end-live-resize after an animated programmatic
    // setFrame. Only persist a size that came from a user dragging an edge.
    func windowWillStartLiveResize(_ notification: Notification) {
        userIsResizing = false
        guard let window, let event = NSApp?.currentEvent, event.window === window,
              !isAdjustingFrame, !isAnimatingFrame else { return }
        userIsResizing = event.type == .leftMouseDown || event.type == .leftMouseDragged
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        defer { userIsResizing = false }
        guard userIsResizing, !isAdjustingFrame, !isAnimatingFrame, let window,
              !presentation.isOverview, !presentation.isCollapsed else { return }
        let layout = presentation.stackLayout
        let extra = CGFloat(max(0, layout.frames.count - 1))
        let inset = 2 * PreviewStackLayout.margin
        let w = window.frame.width - inset - extra * PreviewStackLayout.offset.width
        let h = window.frame.height - inset - extra * PreviewStackLayout.offset.height
        userScale = min(2, max(0.75, max(w, h) / PreviewStackLayout.baseWidth))
        presentation.isEnlarged = false
        presentation.baseCardScale = userScale
        UserDefaults.standard.set(Double(userScale), forKey: Self.scaleDefaultsKey)
        if window.isVisible {
            adaptFrame(animated: false)
        }
    }

    private func cancelDock() {
        stopDockClock?()
        stopDockClock = nil
        dockFrame = nil
        savePositionTask?.cancel()
    }

    private func dock(_ drag: PreviewStackMotion.Drag) {
        guard let window, window.isVisible, !presentation.isCollapsed else { return }
        cancelDock()
        let initial = window.frame
        let screen = Self.visibleFrame(for: window)
        let corner = PreviewCorner.nearest(frame: initial, visible: screen, velocity: drag.velocity)
        let end = corner.origin(size: initial.size, visible: screen)
        let start = initial.origin
        let distance = hypot(end.x - start.x, end.y - start.y)
        let v = drag.releaseVelocity(distance: 0)
        let length = max(1, hypot(v.x, v.y))
        let bend = min(70, distance / 3, length * 0.20)
        let mid = CGPoint(x: (start.x + end.x) * 0.5 + bend * v.x / length,
                          y: (start.y + end.y) * 0.5 - bend * v.y / length)
        presentation.corner = corner
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || distance <= 0.5 {
            window.setFrameOrigin(end)
            constrainFrame(of: window, save: true)
            return
        }
        let started = ProcessInfo.processInfo.systemUptime
        let pixelScale = max(window.backingScaleFactor, 1)
        dockFrame = { [weak self, weak window] in
            guard let self else { return }
            guard let window, window.isVisible, initial.size == window.frame.size,
                  !window.inLiveResize else { self.cancelDock(); return }
            let progress = (ProcessInfo.processInfo.systemUptime - started) / 0.32
            let point = PreviewCorner.travel(from: start, control: mid, to: end, progress: progress)
            let origin = CGPoint(x: (point.x * pixelScale).rounded() / pixelScale,
                                 y: (point.y * pixelScale).rounded() / pixelScale)
            let before = window.frame.origin
            if origin != before {
                window.setFrameOrigin(origin)
                let after = window.frame.origin
                if after != before {
                    self.presentation.dockMovement.send(CGPoint(x: after.x - before.x, y: before.y - after.y))
                }
            }
            if progress >= 1 {
                self.cancelDock()
                self.constrainFrame(of: window, save: true)
            }
        }
        // Drive travel from display callbacks, including during mouse tracking.
        // A slow frame advances along the same time-based curve without a backlog.
        if #available(macOS 14, *) {
            let link = window.displayLink(target: self, selector: #selector(advanceDock(_:)))
            stopDockClock = { link.invalidate() }
            link.add(to: .main, forMode: .common)
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(advanceDock(_:)),
                              userInfo: nil, repeats: true)
            stopDockClock = { timer.invalidate() }
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    @objc private func advanceDock(_ sender: Any) { dockFrame?() }

    func windowDidMove(_ notification: Notification) {
        guard dockFrame == nil, !isAdjustingFrame, !isAnimatingFrame, let window else { return }
        // Do not query displays, clamp the frame or write preferences on
        // each drag tick. Settle once the live movement has ended.
        savePositionTask?.cancel()
        savePositionTask = Task { @MainActor [weak self, weak window] in
            do { try await Task.sleep(for: .milliseconds(165)) } catch { return }
            guard let self, let window, window.isVisible, !self.isAnimatingFrame else { return }
            self.constrainFrame(of: window, save: true)
        }
    }

    private func hideForCurrentSession() {
        hiddenSessionID = presentation.session?.id
        hide()
    }

    private func adaptFrame(animated: Bool) {
        guard let window, !presentation.isCollapsed else { return }
        let visible = Self.visibleFrame(for: window)
        window.maxSize = PIPPlacement.maximumSize(on: visible)
        let layout = presentation.stackLayout
        lastLayout = layout
        wasEnlarged = presentation.isEnlarged
        let base = layout.size
        let inset = 2 * PreviewStackLayout.margin
        let scale = min(1, (window.maxSize.width - inset) / base.width,
                        (window.maxSize.height - inset) / base.height)
        let target = PIPPlacement.anchoredRect(from: window.frame,
            newSize: CGSize(width: ceil(base.width * scale) + inset, height: ceil(base.height * scale) + inset), in: visible)
        if abs(target.minX - window.frame.minX) < 1,
           abs(target.minY - window.frame.minY) < 1,
           abs(target.width - window.frame.width) < 1,
           abs(target.height - window.frame.height) < 1 {
            return
        }
        expandedSize = target.size
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            resizeAnimationGeneration += 1
            let gen = resizeAnimationGeneration
            isAnimatingFrame = true
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.21
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                window.animator().setFrame(target, display: true)
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, self.resizeAnimationGeneration == gen else { return }
                    self.isAnimatingFrame = false
                }
            })
        } else {
            resizeAnimationGeneration += 1
            isAnimatingFrame = false
            isAdjustingFrame = true
            window.setFrame(target, display: true)
            isAdjustingFrame = false
        }
    }

    private func resizeForCollapse(_ collapsed: Bool) {
        guard let window else { return }
        resizeAnimationGeneration += 1
        isAnimatingFrame = false
        let current = window.frame
        let visible = Self.visibleFrame(for: window)
        let targetSize: NSSize
        if collapsed {
            targetSize = NSSize(width: min(274, max(196, current.width)), height: PIPPlacement.collapsedHeight)
        } else {
            adaptFrame(animated: false)
            return
        }
        let rect = NSRect(x: current.maxX - targetSize.width, y: current.maxY - targetSize.height,
                          width: targetSize.width, height: targetSize.height)
        let safeRect = PIPPlacement.constrained(rect, to: visible)
        isAdjustingFrame = true
        window.setFrame(safeRect, display: true)
        isAdjustingFrame = false
    }

    private static func initialFrame() -> NSRect {
        let visible = visibleFrame()
        let width = min(PreviewStackLayout.baseWidth, visible.width)
        let height = min(146, visible.height)
        return PIPPlacement.constrained(
            NSRect(x: visible.maxX - width - 24, y: visible.maxY - height - 28, width: width, height: height),
            to: visible
        )
    }

    private static func restoredFrame() -> NSRect? {
        guard let value = UserDefaults.standard.string(forKey: frameDefaultsKey) else { return nil }
        let frame = NSRectFromString(value)
        guard frame.minX.isFinite, frame.minY.isFinite,
              frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0 else { return nil }
        let display = NSScreen.screens.max {
            let a = $0.frame.intersection(frame), b = $1.frame.intersection(frame)
            return a.width * a.height < b.width * b.height
        }
        if let display, display.frame.intersects(frame) { return PIPPlacement.constrained(frame, to: display.visibleFrame) }
        return PIPPlacement.constrained(frame, to: visibleFrame())
    }

    private static func visibleFrame(for window: NSWindow? = nil) -> NSRect {
        (window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    private func constrainFrame(of window: NSWindow, save: Bool) {
        guard !isAdjustingFrame else { return }
        isAdjustingFrame = true
        let visible = Self.visibleFrame(for: window)
        window.maxSize = PIPPlacement.maximumSize(on: visible)
        let safeFrame = PIPPlacement.constrained(window.frame, to: visible)
        if !NSEqualRects(window.frame, safeFrame) {
            window.setFrame(safeFrame, display: true)
        }
        let current = window.frame
        if !presentation.isCollapsed {
            expandedSize = current.size
            if save {
                UserDefaults.standard.set(NSStringFromRect(current), forKey: Self.frameDefaultsKey)
            }
        } else if save {
            let expandedFrame = PIPPlacement.constrained(
                NSRect(x: current.minX, y: current.maxY - expandedSize.height,
                       width: current.width, height: expandedSize.height),
                to: visible
            )
            UserDefaults.standard.set(NSStringFromRect(expandedFrame), forKey: Self.frameDefaultsKey)
        }
        isAdjustingFrame = false
    }
}
