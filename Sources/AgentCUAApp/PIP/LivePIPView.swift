import AgentCUACore
import SwiftUI

struct LivePIPView: View {
    @ObservedObject var model: PIPPresentationModel
    let onStop: () -> Void
    let onHide: () -> Void
    var onSelect: (CaptureTarget) -> Void = { _ in }
    var onOpen: (AgentSession) -> Void = { _ in }
    var onDragStart: () -> Void = {}
    var onDock: (PreviewStackMotion.Drag) -> Void = { _ in }
    // Offscreen SwiftUI renders cannot host NSViewRepresentable. The input
    // surface is transparent and only needed in a live window.
    var acceptsPanelDrags = true
    @State private var hovered = false
    @State private var stackMotion = PreviewStackMotion()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var appearance: Animation? {
        let spring = PreviewStackMotion.Spring.appearance
        return reduceMotion ? nil : .interpolatingSpring(mass: 1, stiffness: spring.stiffness,
                                                          damping: spring.damping, initialVelocity: 0)
    }

    private func appearanceTransition(exiting: Bool) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let opacity = exiting ? Animation.easeIn(duration: 0.22) : .easeOut(duration: 0.20)
        let focus = exiting ? Animation.easeIn(duration: 0.24) : .easeOut(duration: 0.28)
        return .scale(scale: 0.72, anchor: .topTrailing).animation(appearance)
            .combined(with: .opacity.animation(opacity))
            .combined(with: .modifier(active: PreviewBlur(radius: 18), identity: PreviewBlur(radius: 0)).animation(focus))
    }


    var body: some View {
        GeometryReader { container in
            if model.isCollapsed {
                collapsed
            } else {
                let cards = model.stackCards
                let plan = PreviewStackMotion.Layout(ids: cards.map(\.id),
                    frames: model.stackLayout.fitted(in: container.size), bounds: container.size,
                    overview: model.isOverview, reduceMotion: reduceMotion || !acceptsPanelDrags)
                ZStack(alignment: .topTrailing) {
                    ForEach(Array(cards.enumerated().reversed()), id: \.element.id) { index, card in
                        let rect = stackMotion.frame(at: index, in: plan)
                        let front = index == 0
                        window(card, front: front, size: rect.size)
                            .frame(width: rect.width, height: rect.height)
                            .shadow(color: .black.opacity(front ? 0.17 : 0.13), radius: front ? 10.5 : 6, y: 3)
                            .position(x: rect.midX, y: rect.midY)
                            .zIndex(Double(cards.count - index))
                            .animation(appearance, value: model.isOverview)
                            .transition(.asymmetric(insertion: appearanceTransition(exiting: false),
                                                    removal: appearanceTransition(exiting: true)))
                    }
                    if hovered || model.isOverview {
                        controls(width: container.size.width)
                            .padding(5)
                            .transition(.opacity)
                            .zIndex(12)
                    }
                    if model.isStreamStale || model.switchError != nil || model.actionPhase == .failed || model.actionPhase == .unconfirmed ||
                        model.session?.deliveryMode == .foreground {
                        status
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding(6)
                            .zIndex(11)
                    }
                }
                .frame(width: container.size.width, height: container.size.height)
                .animation(appearance, value: cards.count)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.12), value: hovered)
                .onAppear { stackMotion.configure(plan) }
                .onReceive(model.dockMovement) { delta in
                    stackMotion.moved(by: delta, programmatic: true)
                }
                .onChange(of: plan) { stackMotion.configure($0) }
                .onDisappear { stackMotion = PreviewStackMotion() }
                .background {
                    // Pause the display clock as soon as all cards settle.
                    if stackMotion.running {
                        TimelineView(.animation) { clock in
                            Color.clear.allowsHitTesting(false)
                                .onChange(of: clock.date) { _ in
                                    stackMotion.tick(at: ProcessInfo.processInfo.systemUptime)
                                }
                        }
                    }
                }
                .onHover { hovering in hovered = hovering }
            }
        }
        .padding(model.isCollapsed ? 0 : PreviewStackLayout.margin)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(model.hostLabel) · \(model.session?.title ?? "Computer Use")")
        .accessibilityAction(named: "Stop session", onStop)
        .accessibilityAction(named: "Hide preview", onHide)
        .accessibilityAction(named: "All windows") { model.isOverview.toggle() }
    }

    private func window(_ card: PreviewWindowCard, front: Bool, size: CGSize) -> some View {
        let lease = model.session
        let open = {
            guard let lease, lease.target == card.target, lease == model.session,
                  model.switchingTarget == nil else { return }
            if lease.target.isDisplay { model.isEnlarged.toggle() }
            else { onOpen(lease) }
        }
        let rect = CGRect(origin: .zero, size: size)
        let radius = min(18, max(4, min(size.width, size.height) * (front ? 0.052 : 0.032)))
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            if let image = card.image {
                Image(nsImage: image)
                    .resizable().interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .accessibilityHidden(true)
            } else {
                Rectangle().fill(.ultraThinMaterial)
                ProgressView().controlSize(.small).frame(width: size.width, height: size.height)
            }
            if front, let cursor = model.cursorPoint, model.image != nil {
                if model.showsDragPath, let start = model.dragStartPoint {
                    Path { path in
                        path.move(to: PreviewGeometry.point(start, in: rect))
                        path.addLine(to: PreviewGeometry.point(cursor, in: rect))
                    }
                    .stroke(.white.opacity(0.65), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [3, 4]))
                }
                CodexGlassCursorOverlay(model: model, location: PreviewGeometry.point(cursor, in: rect), previewRect: rect)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .allowsHitTesting(false)
            }
            if front && !model.isOverview && acceptsPanelDrags {
                PreviewDragSurface(
                    onDown: onDragStart,
                    onClick: open,
                    onMove: { stackMotion.moved(by: $0) },
                    onRelease: { drag, free in
                        stackMotion.released(drag)
                        if model.snapsToEdges && !free { onDock(drag) }
                    }
                )
                    .frame(width: size.width, height: size.height)
                    .accessibilityLabel(card.target.isDisplay ? "Resize preview" : "Open window · " + card.title)
                    .accessibilityAction { open() }
                    .help(card.target.isDisplay ? "Click to resize · Drag to move" : "Click to open · Drag to move")
            }
            if !front || model.isOverview {
                Button {
                    if front { model.isOverview = false }
                    else { onSelect(card.target) }
                } label: {
                    Color.clear.frame(width: size.width, height: size.height).contentShape(shape)
                }
                .buttonStyle(.plain)
                .disabled(!model.canSwitchTarget)
                .accessibilityIdentifier("pip-target-" + card.target.previewNumber)
                .accessibilityLabel((front ? "Current target · " : "Switch target · ") + card.title + " " + card.target.previewNumber)
                .help(card.title + " · " + card.target.previewNumber)
            }
            if model.isOverview {
                Text(card.title + " " + card.target.previewNumber)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.vertical, 3).padding(.horizontal, 7)
                    .background(.regularMaterial, in: Capsule())
                    .frame(maxWidth: size.width - 12, maxHeight: size.height - 12, alignment: .bottomLeading)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .contentShape(shape)
        .contextMenu { menu }
    }

    private var collapsed: some View {
        HStack(spacing: 6) {
            control("rectangle.expand.vertical", "Expand preview") { model.isCollapsed = false }
            Text(model.hostLabel).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 1)
            stop
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial, in: Capsule())
    }

    private func controls(width: CGFloat) -> some View {
        HStack(spacing: 2) {
            if width > 170 {
                control("minus", "Hide preview", onHide)
                control("chevron.down", "Collapse preview") { model.isCollapsed = true }
            }
            if model.showsWindowStrip && width > 110 {
                control(model.isOverview ? "square.stack" : "square.grid.2x2", model.isOverview ? "Stack windows" : "All windows") {
                    model.isOverview.toggle()
                }
                .accessibilityIdentifier("pip-overview")
            }
            if width > 143 {
                control(model.showsDesktopPointer ? "cursorarrow.rays" : "cursorarrow",
                        model.showsDesktopPointer ? "Hide pointer on desktop" : "Show pointer on desktop") {
                    model.showsDesktopPointer.toggle()
                }
                .accessibilityIdentifier("pip-desktop-pointer")
            }
            if width > 91 {
                control(model.isEnlarged ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                        model.isEnlarged ? "Actual preview size" : "Enlarge preview") {
                    model.isEnlarged.toggle()
                }
            }
            stop
        }
        .padding(3)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 0.6))
        .shadow(color: .black.opacity(0.17), radius: 6, y: 2)
    }

    private var status: some View {
        let text = model.switchError ?? (model.actionPhase == .failed || model.actionPhase == .unconfirmed ? model.actionLabel :
            (model.isStreamStale ? "Preview paused" : "Foreground"))
        return Text(text)
            .lineLimit(1)
            .font(.system(size: 10, weight: .medium))
            .padding(.vertical, 4).padding(.horizontal, 8)
            .background(.regularMaterial, in: Capsule())
            .help(text)
    }

    private func control(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon) }
            .buttonStyle(PIPIconButtonStyle())
            .accessibilityLabel(label).help(label)
    }

    private var stop: some View {
        Button(action: onStop) {
            Image(systemName: "stop.fill").font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(.red, in: Circle())
        }
        .buttonStyle(.plain).accessibilityIdentifier("pip-stop")
        .help("Stop session").accessibilityLabel("Stop session")
    }

    @ViewBuilder private var menu: some View {
        Text(model.hostLabel + " · " + (model.session?.title ?? "Computer Use"))
        Text(model.actionLabel + " · \(Int(model.previewUpdatesPerSecond.rounded())) fps")
        Divider()
        ForEach(model.stackCards) { card in
            Button { onSelect(card.target) } label: {
                Label(card.title + " · " + card.target.previewNumber,
                      systemImage: card.target == model.session?.target ? "checkmark" : "macwindow")
            }
            .disabled(card.target == model.session?.target || !model.canSwitchTarget)
        }
        Divider()
        Toggle("Keep on top for this session", isOn: $model.isPinned)
        Toggle("Show pointer on desktop", isOn: $model.showsDesktopPointer)
        Toggle("Enlarge preview", isOn: $model.isEnlarged)
        Toggle("Snap to corner · hold ⌥ to place freely", isOn: $model.snapsToEdges)
        Button("Collapse preview") { model.isCollapsed = true }
        Button("Hide preview", action: onHide)
        Button("Stop session", role: .destructive, action: onStop)
    }
}

private struct PreviewBlur: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.blur(radius: radius)
    }
}

enum PreviewGeometry {
    /// The glyph is drawn and transformed around the same hotspot. The helper
    /// is also used by offscreen image tests of the production cursor overlay.
    static func cursorFrame(tip: CGPoint, in previewRect: NSRect) -> CGRect {
        let size = CodexAgentCursorShape.pointerSize(in: previewRect)
        let center = CodexAgentCursorShape.centerPosition(forTip: tip, size: size)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                      width: size.width, height: size.height)
    }

    static func fittedRect(imageSize: CGSize, container: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(x: (container.width - size.width) / 2, y: (container.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    static func point(_ normalized: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + normalized.x * rect.width, y: rect.minY + normalized.y * rect.height)
    }
}

struct CodexGlassCursorOverlay: View {
    @ObservedObject var model: PIPPresentationModel
    let location: CGPoint
    let previewRect: CGRect

    @Environment(\.displayScale) private var pixelScale
    private var pointerFrame: CGRect { PreviewGeometry.cursorFrame(tip: location, in: previewRect) }
    private var pointerSize: CGSize { pointerFrame.size }

    private var isDragging: Bool {
        model.cursorGesture == .dragging || model.actionKind == "hold"
    }

    private var pressScale: CGFloat {
        if model.showsActionPulse && model.actionPhase == .started { return 0.80 }
        if isDragging { return 0.88 }
        if model.showsActionPulse { return 0.86 }
        return 1.0
    }

    private var rippleColor: Color {
        switch model.cursorGesture {
        case .failed: return .red
        case .rightClick: return .orange
        default: return Color.white
        }
    }

    var body: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.59, green: 0.32, blue: 0.08).opacity(0.93),
                                    Color(red: 0.54, green: 0.31, blue: 0.11).opacity(0.41), .clear],
                           center: .center, startRadius: 0, endRadius: max(12, pointerSize.height * 1.9))
                .frame(width: pointerSize.height * 6, height: pointerSize.height * 6)
                .position(location)
                .allowsHitTesting(false)
            // Subtle tip hold ring while dragging
            if isDragging {
                Circle()
                    .stroke(Color.white.opacity(0.65), lineWidth: 1.0)
                    .frame(width: pointerSize.height * 1.05, height: pointerSize.height * 1.05)
                    .position(location)
                    .transition(.scale.combined(with: .opacity))
            }

            // Delicate tip micro-ripple on click / double-click / right-click / failed
            if model.showsActionPulse || model.actionPhase == .failed {
                Circle()
                    .stroke(rippleColor.opacity(0.85), lineWidth: 1.1)
                    .frame(width: pointerSize.height * 1.25, height: pointerSize.height * 1.25)
                    .scaleEffect(model.actionPhase == .completed ? 1.22 : 0.72)
                    .opacity(model.actionPhase == .completed ? 0.18 : 0.90)
                    .position(location)
                    .id("p1-\(model.lastActionID)")
                    .transition(.scale.combined(with: .opacity))
                    .animation(.easeOut(duration: 0.24), value: model.showsActionPulse)
            }

            if model.cursorGesture == .doubleClick, model.showsActionPulse {
                Circle()
                    .stroke(rippleColor.opacity(0.68), lineWidth: 1.0)
                    .frame(width: pointerSize.height * 1.65, height: pointerSize.height * 1.65)
                    .scaleEffect(model.actionPhase == .completed ? 1.2 : 0.68)
                    .opacity(model.actionPhase == .completed ? 0.12 : 0.80)
                    .position(location)
                    .id("p2-\(model.lastActionID)")
                    .transition(.scale.combined(with: .opacity))
                    .animation(.easeOut(duration: 0.30).delay(0.05), value: model.showsActionPulse)
            }

            // Micro scroll chevron
            if case .scrolling(let dir) = model.cursorGesture {
                let offset = scrollChevronOffset(for: dir)
                Text(scrollChevronSymbol(for: dir))
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.55), radius: 1.5)
                    .position(x: location.x + offset.width, y: location.y + offset.height)
            }

            // Micro blinking typing caret
            if model.cursorGesture == .typing {
                TimelineView(.periodic(from: .now, by: 0.24)) { context in
                    let tick = Int(context.date.timeIntervalSinceReferenceDate / 0.24)
                    RoundedRectangle(cornerRadius: 0.7)
                        .fill(Color.white)
                        .frame(width: 1.4, height: pointerSize.height * 0.65)
                        .opacity(tick % 2 == 0 ? 0.92 : 0.18)
                        .position(x: location.x + pointerSize.width + 2.5,
                                  y: location.y + pointerSize.height * 0.35)
                }
            }

            // Flip near the far edges so the arrow stays visible without moving
            // its tip. Only free moves ease, clicks and drag samples snap exactly.
            pointerBody
                .frame(width: pointerSize.width, height: pointerSize.height)
                .scaleEffect(
                    x: pressScale * model.cursorMotion.stretch,
                    y: pressScale * model.cursorMotion.squashY,
                    anchor: CodexAgentCursorShape.tipAnchor
                )
                .rotationEffect(.radians(model.cursorMotion.tiltRadians), anchor: CodexAgentCursorShape.tipAnchor)
                .animation(.spring(response: 0.15, dampingFraction: 0.76), value: pressScale)
                .animation(.spring(response: 0.16, dampingFraction: 0.78), value: model.cursorMotion)
                .scaleEffect(x: pointerFrame.maxX > previewRect.maxX ? -1 : 1,
                             y: pointerFrame.maxY > previewRect.maxY ? -1 : 1,
                             anchor: CodexAgentCursorShape.tipAnchor)
                .position(x: pointerFrame.midX, y: pointerFrame.midY)
                .animation(model.cursorGesture == .move ? .easeOut(duration: 0.075) : nil, value: model.cursorPoint)
                .animation(nil, value: model.cursorGesture)
                .accessibilityLabel("Agent pointer, \(model.actionPhase.rawValue): \(model.actionLabel)")
        }
    }

    @ViewBuilder
    private var pointerBody: some View {
        if model.cursorGesture == .waiting {
            TimelineView(.animation) { context in
                let phase = sin(context.date.timeIntervalSinceReferenceDate * 4.5) * 0.15 + 0.85
                glassArrow(opacityBoost: phase)
            }
        } else {
            glassArrow(opacityBoost: 1.0)
        }
    }

    private func glassArrow(opacityBoost: Double) -> some View {
        let lensGradient = model.cursorGesture == .failed
            ? LinearGradient(
                stops: [
                    .init(color: Color(red: 1.0, green: 0.42, blue: 0.45), location: 0.0),
                    .init(color: Color(red: 0.95, green: 0.30, blue: 0.48).opacity(0.90), location: 0.45),
                    .init(color: Color(red: 1.0, green: 0.82, blue: 0.86).opacity(0.92), location: 1.0),
                ],
                startPoint: UnitPoint(x: 0.02, y: 0.02),
                endPoint: UnitPoint(x: 0.88, y: 0.88)
            )
            : LinearGradient(
                stops: [
                    .init(color: Color(red: 1, green: 0.83, blue: 0.62).opacity(0.29 * opacityBoost), location: 0.0),
                    .init(color: Color(red: 0.55, green: 0.32, blue: 0.17).opacity(0.47 * opacityBoost), location: 0.38),
                    .init(color: Color.white.opacity(0.19), location: 1.0),
                ],
                startPoint: UnitPoint(x: 0.02, y: 0.02),
                endPoint: UnitPoint(x: 0.88, y: 0.88)
            )

        let glassRim = LinearGradient(
            colors: [Color.white.opacity(0.96), Color.white.opacity(0.52)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        return ZStack {
            Color.white.opacity(0.06)
            lensGradient
            RadialGradient(
                colors: [Color.white.opacity(0.15), Color.clear],
                center: UnitPoint(x: 0.55, y: 0.45),
                startRadius: 0,
                endRadius: pointerSize.height * 0.72
            )
        }
        .clipShape(CodexAgentCursorShape())
        .overlay(
            CodexAgentCursorShape()
                .stroke(glassRim, lineWidth: max(1.12 / pixelScale, pointerSize.height * 0.078))
        )
        .shadow(
            color: (model.cursorGesture == .failed ? Color.red : Color.black).opacity(0.28),
            radius: 2.0, x: -0.2, y: -0.2
        )
        .shadow(color: .black.opacity(0.32), radius: 2.6, x: 0.6, y: 1.4)
    }

    private func scrollChevronSymbol(for dir: ScrollDirection) -> String {
        switch dir {
        case .up: return "▲"
        case .down: return "▼"
        case .left: return "◀"
        case .right: return "▶"
        }
    }

    private func scrollChevronOffset(for dir: ScrollDirection) -> CGSize {
        let gap = pointerSize.height * 0.75
        switch dir {
        case .up: return CGSize(width: pointerSize.width * 0.35, height: -gap * 0.55)
        case .down: return CGSize(width: pointerSize.width * 0.35, height: pointerSize.height + gap * 0.35)
        case .left: return CGSize(width: -gap * 0.65, height: pointerSize.height * 0.35)
        case .right: return CGSize(width: pointerSize.width + gap * 0.5, height: pointerSize.height * 0.35)
        }
    }
}

private struct PIPIconButtonStyle: ButtonStyle {
    var size: CGFloat = 23

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.primary.opacity(configuration.isPressed ? 0.55 : 0.9))
            .frame(width: size, height: size)
            .background(.white.opacity(configuration.isPressed ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 6))
    }
}
