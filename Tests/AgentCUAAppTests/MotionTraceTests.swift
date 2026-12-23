import CoreGraphics
import Foundation
import XCTest
@testable import AgentCUAApp

/// Replay identical irregular timestamps, measured drag paths and corner
/// moves through the production implementation. The reference is numerical
/// data only. No running desktop app or native plug-in is required.
final class MotionTraceTests: XCTestCase {
    func testFiveDepthsAcrossNineTraces() throws {
        typealias Motion = PreviewStackMotion
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Acceptance/WindowBench/Motion")
        func rows(_ name: String, _ separator: Character, count: Int) throws -> [[Double]] {
            try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
                .split(separator: "\n").map { line in
                    let row = try line.split(separator: separator).map { try XCTUnwrap(Double($0)) }
                    guard row.count == count, row.allSatisfy(\.isFinite) else { throw CocoaError(.fileReadCorruptFile) }
                    return row
                }
        }
        let trace = try rows("trace.tsv", "\t", count: 7)
        let expected = try rows("expected.csv", ",", count: 12)
        XCTAssertEqual(Set(trace.map { Int($0[0]) }), Set(0...8))
        XCTAssertEqual(trace.count, 1_086)
        guard expected.count == trace.count * 5 else { return XCTFail("Incomplete reference data") }
        var items = [Motion.Item]()
        var drag = Motion.Drag(timestamp: 1)
        var time = 1.0
        var last = CGPoint.zero
        for (index, row) in trace.enumerated() {
            if row[1] == 0 {
                items = Array(repeating: Motion.Item(position: .zero), count: 5)
                drag = Motion.Drag(timestamp: 1)
                time = 1
                last = .zero
            }
            let point = CGPoint(x: row[5], y: row[6])
            time += row[4]
            if row[2] != 0 {
                drag.record(delta: CGPoint(x: point.x - last.x, y: point.y - last.y), at: time)
            }
            last = point
            for depth in 0..<5 {
                let spring = Motion.Spring.placement(distance: depth, dragging: row[2] != 0, programmatic: row[3] != 0)
                let done = items[depth].advance(to: point, spring: spring, elapsed: row[4])
                let item = items[depth]
                let actual: [Double] = [row[0], row[1], Double(depth), spring.stiffness, spring.damping,
                    item.position.x, item.position.y, item.velocity.x, item.velocity.y, done ? 1 : 0,
                    drag.velocity.x, drag.velocity.y]
                let reference = expected[index * 5 + depth]
                if actual != reference {
                    XCTFail("Motion mismatch in group \(row[0]), frame \(row[1]), depth \(depth). Expected \(reference), found \(actual)")
                    return
                }
            }
        }
    }
}
