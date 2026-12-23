import Foundation

/// Card motion in the preview's flipped coordinate system. The window still
/// moves synchronously with AppKit's drag events. Only the content follows a
/// spring, keeping drag hit testing independent of render or capture rate.
struct PreviewStackMotion {
    struct Spring: Equatable {
        let stiffness: CGFloat
        let damping: CGFloat

        // Entering/exiting the stack uses a different spring from reordering.
        static let appearance = Spring(stiffness: 185, damping: 18)

        static func placement(distance: Int, dragging: Bool, programmatic: Bool = false) -> Spring {
            let steps = CGFloat(abs(distance))
            if steps == 0 {
                return dragging ? Spring(stiffness: 900, damping: 55) : Spring(stiffness: 320, damping: 42)
            }
            let depth = programmatic ? steps * CGFloat(1).addingProduct(steps, 0.45) : steps
            return Spring(stiffness: (dragging ? 260 : 150) / CGFloat(1).addingProduct(depth, 0.18),
                          damping: (dragging ? 32 : 30) / CGFloat(1).addingProduct(depth, 0.08))
        }
    }

    struct Item {
        var position: CGPoint
        var velocity: CGPoint = .zero

        /// Semi-implicit Euler. Use the displacement at the start of the tick
        /// and the updated speed for the two stop conditions.
        mutating func advance(to target: CGPoint, spring: Spring, elapsed: TimeInterval) -> Bool {
            let dt = CGFloat(min(max(elapsed, 1.0 / 120), 1.0 / 30))
            let dx = target.x - position.x
            let dy = target.y - position.y
            velocity.x += (dx * spring.stiffness - velocity.x * spring.damping) * dt
            velocity.y += (dy * spring.stiffness - velocity.y * spring.damping) * dt
            position.x += velocity.x * dt
            position.y += velocity.y * dt
            return hypot(dx, dy) <= 0.5 && hypot(velocity.x, velocity.y) <= 2
        }
    }

    struct Layout: Equatable {
        let ids: [String]
        let frames: [CGRect]
        let bounds: CGSize
        let overview: Bool
        let reduceMotion: Bool
    }

    struct Drag {
        static let threshold: CGFloat = 4
        private(set) var velocity: CGPoint = .zero
        private(set) var timestamp: TimeInterval

        init(timestamp: TimeInterval) { self.timestamp = timestamp }

        mutating func record(delta: CGPoint, at time: TimeInterval) {
            let dt = CGFloat(max(time - timestamp, 1.0 / 240))
            let rate = 1 / dt
            velocity.x = 0.72 * velocity.x + 0.28 * (delta.x * rate)
            velocity.y = 0.72 * velocity.y + 0.28 * (delta.y * rate)
            timestamp = time
        }

        func releaseVelocity(distance: Int) -> CGPoint {
            guard hypot(velocity.x, velocity.y) >= 120 else { return .zero }
            let share = 0.25 / (1 + 0.45 * CGFloat(abs(distance)))
            return CGPoint(x: velocity.x * share, y: velocity.y * share)
        }
    }

    private var layout: Layout?
    private var items: [String: Item] = [:]
    private var previousTick: TimeInterval?
    private var dragging = false
    private var programmatic = false
    private(set) var running = false

    private func compatible(with next: Layout) -> Bool {
        guard let previous = layout, !previous.reduceMotion, !next.reduceMotion,
              !previous.overview, !next.overview, previous.bounds == next.bounds,
              previous.ids.count == next.ids.count else { return false }
        // Live resizing is handled by the panel. Reapply the old positions
        // only when the same windows move between slots.
        return next.ids.enumerated().allSatisfy { i, id in
            guard let old = previous.ids.firstIndex(of: id) else { return false }
            let a = previous.frames[old].size
            let b = next.frames[i].size
            return abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
        }
    }

    mutating func configure(_ next: Layout) {
        guard next != layout else { return }
        if compatible(with: next) {
            // Preserve both position and velocity when another switch arrives
            // before the previous one has finished.
            let changedOrder = layout?.ids != next.ids
            layout = next
            if changedOrder || running { running = true } else { settle() }
        } else {
            layout = next
            dragging = false
            settle()
        }
    }

    private mutating func settle() {
        running = false
        previousTick = nil
        programmatic = false
        items.removeAll(keepingCapacity: true)
        guard let layout else { return }
        for (key, frame) in zip(layout.ids, layout.frames) {
            items[key] = Item(position: frame.origin)
        }
    }

    /// Translate previous content positions by the change of panel origin
    /// before integrating in the new coordinate system.
    mutating func moved(by delta: CGPoint, programmatic: Bool = false) {
        guard let layout, !layout.reduceMotion, !layout.overview else { return }
        for id in layout.ids {
            items[id]?.position.x -= delta.x
            items[id]?.position.y -= delta.y
        }
        self.programmatic = programmatic
        dragging = !programmatic
        running = true
    }

    mutating func released(_ drag: Drag) {
        guard let layout, dragging else { return }
        dragging = false
        for (i, id) in layout.ids.enumerated() {
            items[id]?.velocity = drag.releaseVelocity(distance: i)
        }
        running = true
    }

    mutating func tick(at timestamp: TimeInterval) {
        guard running, let layout else { return }
        let dt = previousTick.map { timestamp - $0 } ?? 1.0 / 60
        guard dt > 0 else { return }
        previousTick = timestamp
        var settled = true
        for (i, id) in layout.ids.enumerated() {
            let spring = Spring.placement(distance: i, dragging: dragging, programmatic: programmatic)
            if items[id]?.advance(to: layout.frames[i].origin, spring: spring, elapsed: dt) == false {
                settled = false
            }
        }
        if settled { settle() }
    }

    func frame(at index: Int, in plan: Layout) -> CGRect {
        let rect = plan.frames[index]
        guard running || layout?.ids != plan.ids,
              (layout == plan || compatible(with: plan)),
              let item = items[plan.ids[index]] else { return rect }
        // The window has a finite transparent margin. Fast drags may exceed
        // it. Bound presentation only, leaving the integrated state intact.
        let bleed = PreviewStackLayout.margin - 4
        let x = min(max(-bleed, item.position.x), plan.bounds.width - rect.width + bleed)
        let y = min(max(-bleed, item.position.y), plan.bounds.height - rect.height + bleed)
        return CGRect(origin: CGPoint(x: x, y: y), size: rect.size)
    }
}
