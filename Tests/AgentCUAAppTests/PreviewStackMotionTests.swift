import Foundation
import XCTest
@testable import AgentCUAApp

final class PreviewStackMotionTests: XCTestCase {
    private typealias Motion = PreviewStackMotion

    private func plan(_ ids: [String], reduced: Bool = false, scale: CGFloat = 1) -> Motion.Layout {
        let layout = PreviewStackLayout(aspects: ids.map { _ in 1.4 })
        let size = CGSize(width: layout.size.width * scale, height: layout.size.height * scale)
        return Motion.Layout(ids: ids, frames: layout.fitted(in: size), bounds: size,
                             overview: false, reduceMotion: reduced)
    }

    func testSpringsSeparateAppearanceReorderDragAndDepth() {
        XCTAssertEqual(Motion.Spring.appearance, .init(stiffness: 185, damping: 18))
        XCTAssertEqual(Motion.Spring.placement(distance: 0, dragging: false), .init(stiffness: 320, damping: 42))
        XCTAssertEqual(Motion.Spring.placement(distance: 0, dragging: true), .init(stiffness: 900, damping: 55))
        let rear = Motion.Spring.placement(distance: 1, dragging: false)
        XCTAssertEqual(rear.stiffness, 150 / 1.18, accuracy: 0.000001)
        XCTAssertEqual(rear.damping, 30 / 1.08, accuracy: 0.000001)
        let deep = Motion.Spring.placement(distance: 2, dragging: true)
        XCTAssertEqual(deep.stiffness, 260 / 1.36, accuracy: 0.000001)
        XCTAssertEqual(deep.damping, 32 / 1.16, accuracy: 0.000001)
        let curve = Motion.Spring.placement(distance: 2, dragging: false, programmatic: true)
        XCTAssertEqual(curve.stiffness, 150 / 1.684, accuracy: 0.000001)
        XCTAssertEqual(curve.damping, 30 / 1.304, accuracy: 0.000001)
    }

    func testSemiImplicitIntegrationClampsFrameTime() {
        let goal = CGPoint(x: 28, y: -22)
        let spring = Motion.Spring.placement(distance: 0, dragging: false)
        for (elapsed, hz) in [(0.001, 120.0), (1.0 / 60, 60.0), (0.3, 30.0)] {
            var item = Motion.Item(position: .zero)
            XCTAssertFalse(item.advance(to: goal, spring: spring, elapsed: elapsed))
            XCTAssertEqual(item.velocity.x, 28 * 320 / hz, accuracy: 1e-8)
            XCTAssertEqual(item.position.y, -22 * 320 / (hz * hz), accuracy: 1e-8)
        }
        var atTolerance = Motion.Item(position: CGPoint(x: 0.5, y: 0))
        XCTAssertTrue(atTolerance.advance(to: .zero, spring: spring, elapsed: 1.0 / 120))
        var stillFast = Motion.Item(position: .zero, velocity: CGPoint(x: 5, y: 0))
        XCTAssertFalse(stillFast.advance(to: .zero, spring: spring, elapsed: 1.0 / 120))
    }

    func testRapidRetargetPreservesIdentityAndReachesRestWithoutMoreFrames() {
        for hz in [30.0, 60.0, 120.0] {
            var motion = Motion()
            let start = plan(["A", "B", "C", "D"])
            let first = plan(["D", "A", "B", "C"])
            let second = plan(["C", "D", "A", "B"])
            motion.configure(start)
            XCTAssertEqual(motion.frame(at: 0, in: first), start.frames[3])
            motion.configure(first)
            motion.tick(at: 1)
            let d = motion.frame(at: 0, in: first)
            XCTAssertGreaterThan(d.minX, start.frames[3].minX)
            XCTAssertLessThan(d.minX, first.frames[0].minX)
            motion.configure(second)
            XCTAssertEqual(motion.frame(at: 1, in: second), d)
            for i in 1...240 { motion.tick(at: 1 + Double(i) / hz) }
            XCTAssertFalse(motion.running)
            for i in second.ids.indices { XCTAssertEqual(motion.frame(at: i, in: second), second.frames[i]) }
        }
    }

    func testDragFollowsWithoutChangingPanelGeometry() {
        var motion = Motion()
        let layout = plan(["A", "B"])
        motion.configure(layout)
        motion.moved(by: CGPoint(x: 8, y: 0))
        motion.tick(at: 1)
        let lead = motion.frame(at: 0, in: layout)
        let rear = motion.frame(at: 1, in: layout)
        XCTAssertEqual(lead.minX - layout.frames[0].minX, -6, accuracy: 1e-6)
        XCTAssertLessThan(rear.minX - layout.frames[1].minX, -6)
        var gesture = Motion.Drag(timestamp: 0)
        gesture.record(delta: CGPoint(x: 6, y: 0), at: 0.01)
        XCTAssertEqual(gesture.releaseVelocity(distance: 0).x, 42, accuracy: 1e-6)
        XCTAssertEqual(gesture.releaseVelocity(distance: 1).x, 42 / 1.45, accuracy: 1e-6)
        motion.released(gesture)
        for i in 1...120 { motion.tick(at: 1 + Double(i) / 60) }
        XCTAssertFalse(motion.running)
        XCTAssertEqual(motion.frame(at: 0, in: layout), layout.frames[0])
    }

    func testThumbnailRoundingDoesNotEndPromotionOnTheSecondFrame() {
        var motion = Motion()
        let start = plan(["A", "B"])
        let next = plan(["B", "A"])
        motion.configure(start)
        motion.configure(next)
        motion.tick(at: 1)
        var frames = next.frames
        frames[0].size.height += 0.17
        frames[1].size.width -= 0.12
        let decoded = Motion.Layout(ids: next.ids, frames: frames, bounds: next.bounds, overview: false, reduceMotion: false)
        let before = motion.frame(at: 0, in: next)
        motion.configure(decoded)
        XCTAssertTrue(motion.running)
        XCTAssertEqual(motion.frame(at: 0, in: decoded).origin, before.origin)
        motion.tick(at: 1.016)
        XCTAssertNotEqual(motion.frame(at: 0, in: decoded).origin, frames[0].origin)
        for i in 2...180 { motion.tick(at: 1 + Double(i) / 60) }
        XCTAssertEqual(motion.frame(at: 0, in: decoded), frames[0])
        XCTAssertFalse(motion.running)
    }

    func testDockUsesProgrammaticDepthAndInterruptsOnDrag() {
        var motion = Motion()
        let layout = plan(["A", "B", "C"])
        motion.configure(layout)
        motion.moved(by: CGPoint(x: 6, y: 0), programmatic: true)
        motion.tick(at: 3)
        for i in layout.ids.indices {
            let d = CGFloat(i) * (1 + 0.45 * CGFloat(i))
            let k = i == 0 ? 320 : 150 / (1 + 0.18 * d)
            XCTAssertEqual(motion.frame(at: i, in: layout).minX,
                           layout.frames[i].minX - 6 + 6 * k / 3600, accuracy: 1e-6)
        }
        motion.moved(by: CGPoint(x: -4, y: 0))
        motion.tick(at: 3 + 1.0 / 60)
        motion.released(Motion.Drag(timestamp: 3.1))
        for i in 1...160 { motion.tick(at: 3.1 + Double(i) / 60) }
        XCTAssertFalse(motion.running)
        XCTAssertEqual(motion.frame(at: 0, in: layout), layout.frames[0])
    }

    func testReducedMotionOrResizingBypassesRunningSpring() {
        var motion = Motion()
        let start = plan(["A", "B"])
        motion.configure(start)
        motion.configure(plan(["B", "A"]))
        XCTAssertTrue(motion.running)
        let bigger = plan(["B", "A"], scale: 2)
        motion.configure(bigger)
        XCTAssertFalse(motion.running)
        XCTAssertEqual(motion.frame(at: 0, in: bigger), bigger.frames[0])
        let reduced = plan(["A", "B"], reduced: true)
        motion.configure(reduced)
        motion.moved(by: CGPoint(x: -90, y: 620))
        motion.tick(at: 42)
        XCTAssertFalse(motion.running)
        XCTAssertEqual(motion.frame(at: 1, in: reduced), reduced.frames[1])
        XCTAssertEqual(Motion.Drag.threshold, 4)
    }
}
