import AppKit
import AgentCUACore
import SwiftUI
import XCTest
@testable import AgentCUAApp

@MainActor
final class PreviewWindowTests: XCTestCase {
    private func session(window: UInt32 = 1, generation: UInt64 = 1, scope: ClientScope = .control,
                         lease: String = "lease") -> AgentSession {
        AgentSession(id: "session", clientID: "client", clientName: "Test client", scope: scope,
                     title: "Preview geometry", target: .window(id: window),
                     targetGeneration: generation, leaseNonce: lease)
    }

    private func frame(id: String, time: UInt64 = 1) throws -> FrameSnapshot {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 920, pixelsHigh: 664,
                                                 bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                                 isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                                 bitsPerPixel: 0))
        let data = try XCTUnwrap(rep.bitmapData)
        memset(data, 18, rep.bytesPerRow * rep.pixelsHigh)
        return FrameSnapshot(id: id, capturedAtMonotonicNanoseconds: time, pixelWidth: 920, pixelHeight: 664,
                             logicalBounds: ScreenRect(x: -920, y: 184, width: 448, height: 324),
                             contentRectPixels: ScreenRect(x: 12, y: 8, width: 896, height: 648),
                             jpeg: try XCTUnwrap(rep.representation(using: .jpeg, properties: [:])))
    }

    private func waitFor(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Preview did not reach the expected state")
        throw CancellationError()
    }

    func testMultiWindowSelectionPreservesControlsAndDropsLateFramesAndTitles() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let a = session()
        let b = session(window: 2, generation: 2)
        let (framesA, framesASink) = AsyncStream<FrameSnapshot>.makeStream()
        let (framesB, framesBSink) = AsyncStream<FrameSnapshot>.makeStream()
        let (eventsA, eventsASink) = AsyncStream<ActionEvent>.makeStream()
        let (eventsB, eventsBSink) = AsyncStream<ActionEvent>.makeStream()
        defer { framesASink.finish(); framesBSink.finish(); eventsASink.finish(); eventsBSink.finish(); model.disconnect() }
        let first = try frame(id: "first", time: 10)
        let second = try frame(id: "second", time: 20)
        let sourceA = WindowPreview(target: a.target, frame: first)
        let sourceB = WindowPreview(target: b.target, frame: second)
        model.connect(session: a, targetName: "A", frames: framesA, actions: eventsA)
        framesASink.yield(first)
        try await waitFor { model.frame?.id == "first" }
        await model.updateWindowCards([sourceA, sourceB], for: a)
        XCTAssertEqual(model.windowCards.map(\.title), ["A", "Window 2"])
        XCTAssertEqual(model.windowCards[1].image?.size.width, 640)
        XCTAssertNil(model.beginTargetSwitch(to: .window(id: 99)))
        XCTAssertNil(model.beginTargetSwitch(to: a.target))
        XCTAssertEqual(model.beginTargetSwitch(to: b.target), a)
        XCTAssertNil(model.beginTargetSwitch(to: b.target))
        model.targetSwitchFailed(SessionError.notFound, in: a)
        XCTAssertNotNil(model.switchError)
        XCTAssertEqual(model.beginTargetSwitch(to: b.target), a)
        XCTAssertNil(model.switchError)
        model.isCollapsed = true
        model.connect(session: b, targetName: "B", frames: framesB, actions: eventsB)
        XCTAssertTrue(model.isCollapsed)
        XCTAssertTrue(model.showsWindowStrip)
        XCTAssertNil(model.switchingTarget)
        XCTAssertNil(model.image)
        framesBSink.yield(second)
        framesASink.yield(try frame(id: "late", time: 99))
        framesBSink.yield(try frame(id: "reordered", time: 5))
        eventsASink.yield(ActionEvent(actionID: "old", sessionID: a.id, label: "Click",
                                      screenPoint: ScreenPoint(x: -700, y: 300),
                                      emittedAtMonotonicNanoseconds: 100, kind: .click, phase: .completed))
        try await waitFor { model.frame?.id == "second" }
        model.updateTargetName("late name", sessionID: a.id, generation: a.targetGeneration)
        await model.updateWindowCards([sourceB, sourceA], for: b)
        await model.updateWindowCards([sourceA], for: a)
        XCTAssertEqual(model.windowCards.map(\.title), ["A", "B"])
        XCTAssertNotNil(model.windowCards.first?.image)
        XCTAssertEqual(model.targetLabel, "B")
        XCTAssertNil(model.desktopPointer)
        XCTAssertNil(model.cursorPoint)
        XCTAssertEqual(model.frame?.id, "second")
        model.connect(session: a, frames: .init { $0.finish() }, actions: .init { $0.finish() })
        XCTAssertEqual(model.session, b)
        model.connect(session: session(lease: "new"), frames: .init { $0.finish() }, actions: .init { $0.finish() })
        XCTAssertFalse(model.isCollapsed)
        XCTAssertFalse(model.showsWindowStrip)
        XCTAssertEqual(model.targetLabel, "Window 1")
        XCTAssertNil(model.frame)
    }

    func testWarmSwitchHasNoBlankCardBeforeFirstNewFrame() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let a = session()
        let b = session(window: 2, generation: 2)
        let (frames, sink) = AsyncStream<FrameSnapshot>.makeStream()
        defer { sink.finish(); model.disconnect() }
        let sourceA = WindowPreview(target: a.target, frame: try frame(id: "a"))
        let sourceB = WindowPreview(target: b.target, frame: try frame(id: "b"))
        model.connect(session: a, frames: frames, actions: .init { $0.finish() })
        sink.yield(sourceA.frame)
        try await waitFor { model.frame != nil }
        await model.updateWindowCards([sourceA, sourceB], for: a)
        let warm = try XCTUnwrap(model.windowCards.last?.image)
        XCTAssertEqual(model.beginTargetSwitch(to: b.target), a)
        model.connect(session: b, frames: .init { $0.finish() }, actions: .init { $0.finish() })
        let newer = WindowPreview(target: b.target, frame: try frame(id: "new-b", time: 20))
        await model.updateWindowCards([newer, sourceA], for: b)
        XCTAssertEqual(model.stackCards.map(\.target), [b.target, a.target])
        XCTAssertTrue(model.stackCards.first?.image === warm)
        XCTAssertTrue(model.stackCards.allSatisfy { $0.image != nil })
        XCTAssertEqual(model.windowCards.first(where: { $0.target == b.target })?.frameID, "b")
        XCTAssertNil(model.frame)
        model.connect(session: session(lease: "new"), frames: .init { $0.finish() }, actions: .init { $0.finish() })
        XCTAssertNil(model.stackCards.first?.image)
    }

    func testUnconfirmedPressShowsNeutralStateAndDoesNotBlockSwitching() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let (events, input) = AsyncStream<ActionEvent>.makeStream()
        defer { input.finish(); model.disconnect() }
        let active = session()
        model.connect(session: active, frames: .init { $0.finish() }, actions: events)
        let click = ActionEvent(actionID: "a", sessionID: active.id, label: "Click",
                                screenPoint: nil, emittedAtMonotonicNanoseconds: 9,
                                kind: .click, phase: .unconfirmed)
        input.yield(click)
        try await waitFor { model.actionPhase == .unconfirmed }
        XCTAssertEqual(model.actionLabel, "Unconfirmed · Click")
        XCTAssertNotEqual(model.cursorGesture, .failed)
        XCTAssertTrue(model.canSwitchTarget)
    }

    func testSwitchingDisabledInObserveModeAndWhileInputIsInFlight() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        defer { model.disconnect() }
        let a = session(scope: .observe)
        let b = session(window: 2, generation: 2)
        let sources = [WindowPreview(target: a.target, frame: try frame(id: "a")),
                       WindowPreview(target: b.target, frame: try frame(id: "b"))]
        model.connect(session: a, frames: .init { $0.finish() }, actions: .init { $0.finish() })
        await model.updateWindowCards(sources, for: a)
        XCTAssertTrue(model.showsWindowStrip)
        XCTAssertNil(model.beginTargetSwitch(to: b.target))
        let (events, input) = AsyncStream<ActionEvent>.makeStream()
        defer { input.finish() }
        model.connect(session: b, frames: .init { $0.finish() }, actions: events)
        await model.updateWindowCards(sources, for: b)
        let started = ActionEvent(actionID: "drag", sessionID: b.id, label: "Drag", screenPoint: nil,
                                  emittedAtMonotonicNanoseconds: 9, kind: .drag, phase: .started)
        input.yield(started)
        try await waitFor { model.actionPhase == .started }
        XCTAssertNil(model.beginTargetSwitch(to: a.target))
        input.yield(started.withPhase(.completed, emittedAtMonotonicNanoseconds: 10))
        input.yield(started.withPhase(.progress, emittedAtMonotonicNanoseconds: 9))
        try await waitFor { model.canSwitchTarget }
        XCTAssertEqual(model.beginTargetSwitch(to: a.target), b)
    }

    func testOverlayRejectsObstructionMovedTargetAndExpiredEvent() {
        let sample = DesktopPointerSample(sessionID: "a", generation: 1, target: .window(id: 11),
                                          bounds: ScreenRect(x: -500, y: -100, width: 300, height: 200),
                                          point: ScreenPoint(x: -300, y: -20), emittedAt: 100, gesture: .move)
        typealias Entry = (id: UInt32, bounds: CGRect, layer: Int, alpha: Double)
        let area = CGRect(x: -500, y: -100, width: 300, height: 200)
        let target: Entry = (11, area, 0, 1)
        let cursor: Entry = (99, area, 4, 1)
        let covered: Entry = (33, area, 0, 1)
        let popup: Entry = (34, area, 5, 0.95)
        let transparent: Entry = (37, area, 1, 0)
        let moved: Entry = (11, area.offsetBy(dx: 5, dy: 7), 0, 1)
        let unobstructed: Entry = (38, area.offsetBy(dx: 301, dy: 0), 0, 1)
        func visible(_ stack: [Entry]) -> Bool { sample.canShow(over: stack, excluding: 99) { $0 } }
        XCTAssertTrue(visible([cursor, transparent, unobstructed, target, covered]))
        XCTAssertFalse(visible([covered, target]))
        XCTAssertFalse(visible([popup, target]))
        XCTAssertFalse(visible([moved]))
        XCTAssertFalse(visible([]))
        XCTAssertEqual(sample.panelOrigin(primaryTop: 982, tipInset: 20), CGPoint(x: -320, y: 982))
        XCTAssertFalse(sample.isCurrent(at: 99))
        XCTAssertTrue(sample.isCurrent(at: 101))
        XCTAssertFalse(sample.isCurrent(at: 100 + DesktopPointerSample.lifetime))
    }

    func testStackMatchesReferenceWithoutOuterChrome() throws {
        let a: CGFloat = 460 / 332, b: CGFloat = 630 / 496
        let single = PreviewStackLayout(aspects: [a])
        XCTAssertEqual(single.frames.first, CGRect(x: 0, y: 0, width: 200, height: 200 / a))
        let pair = PreviewStackLayout(aspects: [a, b])
        XCTAssertEqual(pair.size, PreviewStackLayout(aspects: [b, a]).size)
        XCTAssertEqual(pair.size.width, 228)
        XCTAssertEqual(pair.frames[0].origin, CGPoint(x: 28, y: 0))
        XCTAssertEqual(pair.frames[1].origin, CGPoint(x: 0, y: 22))
        XCTAssertEqual(pair.size.height, 22 + 200 / b, accuracy: 0.01)
        let four = PreviewStackLayout(aspects: [a, b, a, b], overview: true)
        let grid = four.fitted(in: CGSize(width: 520, height: 400))
        for (i, rect) in grid.enumerated() {
            XCTAssertEqual(rect.width / rect.height, i % 2 == 0 ? a : b, accuracy: 0.01)
            for other in grid.dropFirst(i + 1) { XCTAssertFalse(other.intersects(rect)) }
        }
    }

    /// Check the final image after SwiftUI layout and drawing. This measures
    /// distance from the intended hotspot to the nearest bright arrow pixel
    /// against a dark JPEG. It is not a WindowServer screenshot benchmark.
    func testRenderedHotspotAcrossFittedFramesInSingleAndMultiWindowPreview() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let selected = session()
        let (frames, output) = AsyncStream<FrameSnapshot>.makeStream()
        let (events, input) = AsyncStream<ActionEvent>.makeStream()
        model.connect(session: selected, targetName: "Workspace", frames: frames, actions: events)
        defer { output.finish(); input.finish(); model.disconnect() }
        let image = try frame(id: "render", time: DispatchTime.now().uptimeNanoseconds)
        output.yield(image)
        try await waitFor { model.frame?.id == "render" }
        let pixels: [CGPoint] = [CGPoint(x: 13, y: 10), CGPoint(x: 162.5, y: 148.5), CGPoint(x: 460.5, y: 332),
                                 CGPoint(x: 795, y: 483), CGPoint(x: 907, y: 655)]
        var distances: [CGFloat] = []
        var index = 0
        for width: CGFloat in [240, 540] {
            let targets = (1...(width == 540 ? 4 : 1)).map { WindowPreview(target: .window(id: UInt32($0)), frame: image) }
            await model.updateWindowCards(targets, for: selected)
            let height = ceil(width * model.stackLayout.size.height / model.stackLayout.size.width)
            let rect = try XCTUnwrap(model.stackLayout.fitted(in: CGSize(width: width, height: height)).first)
            for scale: CGFloat in [1, 2] {
                for pixel in pixels {
                    index += 1
                    let point = try CoordinateMapper.screenPoint(pixelX: pixel.x, pixelY: pixel.y, in: image)
                    input.yield(ActionEvent(actionID: "event-\(index)", sessionID: selected.id, label: "Move pointer",
                                            screenPoint: point, emittedAtMonotonicNanoseconds: UInt64(index),
                                            kind: .move, phase: .completed))
                    try await waitFor { model.lastActionID == "event-\(index)" }
                    let renderer = ImageRenderer(content: LivePIPView(model: model, onStop: {}, onHide: {}, acceptsPanelDrags: false)
                        .environment(\.displayScale, scale)
                        .frame(width: width + 2 * PreviewStackLayout.margin, height: height + 2 * PreviewStackLayout.margin))
                    renderer.scale = scale
                    let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                    let x = (PreviewStackLayout.margin + rect.minX + rect.width * pixel.x / 920) * scale
                    let y = (PreviewStackLayout.margin + rect.minY + rect.height * pixel.y / 664) * scale
                    let distance = nearestBrightPixel(to: CGPoint(x: x, y: y), in: bitmap)
                    if let directory = ProcessInfo.processInfo.environment["CUA_PIP_RENDER_DIR"],
                       index == 8 || index == 18 {
                        let path = URL(fileURLWithPath: directory).appendingPathComponent("preview-\(index).png")
                        try bitmap.representation(using: .png, properties: [:])?.write(to: path)
                    }
                    XCTAssertLessThanOrEqual(distance, 2 * scale, "pixel \(pixel), scale \(scale), panel width \(width)")
                    distances.append(distance / scale)
                }
            }
        }
        XCTAssertEqual(distances.count, 20)
        print("Offscreen pointer tests \(distances.count), nearest bright point p95 \(distances.sorted()[18]) pt, max \(distances.max() ?? 0) pt")
    }

    private func nearestBrightPixel(to point: CGPoint, in rep: NSBitmapImageRep) -> CGFloat {
        var distance = CGFloat.infinity
        for x in (Int(point.x) - 6)...(Int(point.x) + 6) {
            for y in (Int(point.y) - 6)...(Int(point.y) + 6) {
                guard x >= 0, x < rep.pixelsWide, y >= 0, y < rep.pixelsHigh,
                      let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      color.greenComponent > 0.65, color.blueComponent > 0.70 else { continue }
                distance = min(distance, hypot(CGFloat(x) + 0.5 - point.x, CGFloat(y) + 0.5 - point.y))
            }
        }
        return distance
    }
}
