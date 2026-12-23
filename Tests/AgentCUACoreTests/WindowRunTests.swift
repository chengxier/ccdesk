import XCTest
@testable import AgentCUACore

final class WindowRunTests: XCTestCase {
    private func plan(_ steps: [JSONValue], extra: [String: JSONValue] = [:]) throws -> WindowRunPlan {
        try WindowRunPlan(["app": .string("Bench"), "request_id": .string("t"), "steps": .array(steps)]
            .merging(extra) { _, b in b })
    }

    func testValidateWholePlanBeforeOpening() throws {
        let click: JSONValue = .object(["click": .string("Go")])
        XCTAssertThrowsError(try plan([click, .object(["click": .string("Go"), "extra": .bool(true)])]))
        XCTAssertThrowsError(try plan([click, .object(["fill": .string("Input")])]))
        XCTAssertThrowsError(try plan([click], extra: ["window_id": .bool(true)]))
        XCTAssertThrowsError(try plan([click], extra: ["delivery_mode": .string("foreground")]))
        XCTAssertThrowsError(try plan([click], extra: ["keep_open": .number(1)]))
        XCTAssertThrowsError(try plan([click, .object(["window_id": .number(1.2)])]))
        XCTAssertThrowsError(try plan([click, .object(["expect": .string(" \n")])]))
        XCTAssertThrowsError(try plan(Array(repeating: click, count: 17)))
        XCTAssertThrowsError(try plan([]))
    }

    func testRequiresControlForInputOrSwitchOnly() throws {
        let read: JSONValue = .object(["read": .bool(true)])
        XCTAssertFalse(try plan([read, .object(["expect": .string("Ready")])]).needsControl)
        XCTAssertTrue(try plan([read, .object(["window_id": .number(2)])]).needsControl)
        let p = try plan([.object(["fill": .string("Name"), "text": .string("A  B")])])
        XCTAssertTrue(p.needsControl)
        XCTAssertEqual(p.steps, [.fill("Name", "A  B")])
        XCTAssertFalse(p.keepOpen)
    }

    func testLeadingWindowCanDisambiguateButDoesNotOverrideOwner() throws {
        let select: JSONValue = .object(["window_id": .number(5)])
        let read: JSONValue = .object(["read": .bool(true)])
        XCTAssertEqual(try plan([select, read]).windowID, 5)
        XCTAssertEqual(try plan([select, read], extra: ["window_id": .number(4)]).windowID, 4)
        XCTAssertNil(try plan([read, select]).windowID)
        let p = try plan([select, read])
        let bounds = ScreenRect(x: 0, y: 0, width: 30, height: 24)
        XCTAssertThrowsError(try p.resolve([CaptureWindow(id: 5, appName: "Other", title: "A", bounds: bounds, isOnScreen: true)]))
    }

    func testOnlyAssertionsAcceptAWholeNumericColumn() throws {
        let bounds = ScreenRect(x: 0, y: 0, width: 24, height: 14)
        func node(_ label: String) -> AccessibilityNode {
            .init(elementRef: "r", role: "AXStaticText", label: label, bounds: bounds, enabled: true)
        }
        let value = node("Progress   10  /  80")
        let snap = AccessibilitySnapshot(id: "s", sessionID: "t", nodes: [value, node("Disallowed 10 / 80")])
        XCTAssertEqual(try WindowRunPlan.select("10 / 80", in: snap, forInput: false), value)
        XCTAssertNil(try WindowRunPlan.select("10 / 80", in: snap, forInput: true))
        XCTAssertNil(try WindowRunPlan.select("0 / 80", in: snap, forInput: false))
        XCTAssertNil(try WindowRunPlan.select("80", in: snap, forInput: false))
        XCTAssertNil(try WindowRunPlan.select("allowed", in: snap, forInput: false))
    }

    func testWindowAndLabelAreExactAndUnambiguous() throws {
        let box = ScreenRect(x: 0, y: 0, width: 12, height: 10)
        let windows = ["Bench", "Workbench", "Bench"].enumerated().map {
            CaptureWindow(id: UInt32($0.offset+1), appName: $0.element, title: "A", bounds: box, isOnScreen: true)
        }
        let p = try plan([.object(["click": .string("Go")])])
        XCTAssertThrowsError(try p.resolve(windows))
        XCTAssertThrowsError(try p.resolve([windows[1]]))
        XCTAssertEqual(try p.resolve(Array(windows.prefix(2))), 1)
        let button = AccessibilityNode(elementRef: "b", role: "AXButton", label: "Go    now", bounds: box, enabled: true)
        func select(_ label: String, _ nodes: [AccessibilityNode], partial: Bool = false) throws -> AccessibilityNode? {
            try WindowRunPlan.select(label, in: .init(id: "t", sessionID: "s", nodes: nodes, isPartial: partial), forInput: true)
        }
        XCTAssertEqual(try select("Go now", [button]), button)
        XCTAssertNil(try select("Go", [button]))
        XCTAssertThrowsError(try select("Go now", [button, button]))
        XCTAssertThrowsError(try select("Go now", [button], partial: true))
    }
}
