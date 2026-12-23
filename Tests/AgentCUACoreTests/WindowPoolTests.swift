import XCTest
@testable import AgentCUACore

/// Simulate independent capture callbacks without requesting screen access,
/// opening windows or posting any input.
final class WindowPoolTests: XCTestCase {
    func testWarmHandoffIsolatesFramesAndReissuesIDsOnReturn() async throws {
        let rig = try await Rig()
        let original = try await rig.screenshot()
        try await rig.prepare(2)
        let secondary = try await rig.source(2)
        let standbyRate = await secondary.rate
        XCTAssertEqual(standbyRate, 4)
        await secondary.send(22)
        try await eventually { await rig.previews().last?.frame.jpeg == Data([22]) }
        let beforeSwitch = try await rig.screenshot()
        XCTAssertEqual(beforeSwitch.id, original.id)
        try await rig.switchTo(2)
        let main = try await rig.source(1)
        let oldRate = await main.rate
        let newRate = await secondary.rate
        XCTAssertEqual(oldRate, 4)
        XCTAssertEqual(newRate, 30)
        await main.send(11)
        try await eventually { await rig.previews().first?.frame.jpeg == Data([11]) }
        let active = try await rig.screenshot()
        XCTAssertEqual(active.jpeg, Data([22]))
        try await rig.switchTo(1)
        let back = try await rig.screenshot()
        XCTAssertEqual(back.jpeg, Data([11]))
        try await rig.switchTo(2)
        let sameFrame = try await rig.screenshot()
        XCTAssertEqual(sameFrame.jpeg, active.jpeg)
        XCTAssertEqual(sameFrame.capturedAtMonotonicNanoseconds, active.capturedAtMonotonicNanoseconds)
        XCTAssertNotEqual(sameFrame.id, active.id)
        let starts = await rig.sources.count
        XCTAssertEqual(starts, 2)
        for old in [original.id, active.id, back.id] {
            do {
                _ = try await rig.hub.frame(id: old, sessionID: rig.id)
                XCTFail("The previous activation must not authorize a click")
            } catch { XCTAssertEqual(error as? FrameHubError, .staleFrame) }
        }
        await rig.pool.stop()
        let empty = await rig.previews()
        XCTAssertTrue(empty.isEmpty)
        let primaryStopped = await main.closed
        let secondaryStopped = await secondary.closed
        XCTAssertTrue(primaryStopped && secondaryStopped)
    }

    func testLeaseIsolationAndFailedWarmupDoNotDisturbCurrentTarget() async throws {
        let rig = try await Rig()
        let current = try await rig.screenshot()
        let foreign = await rig.pool.previews(sessionID: "foreign")
        XCTAssertTrue(foreign.isEmpty)
        do {
            try await rig.pool.prepare(target: .window(id: 2), sessionID: "foreign")
            XCTFail("Preparing another lease's target must fail")
        } catch { XCTAssertEqual(error as? SessionError, .notFound) }
        do {
            try await rig.prepare(99)
            XCTFail("Missing target must not succeed")
        } catch { XCTAssertEqual(error as? ScreenCaptureError, .targetNotFound) }
        let after = try await rig.screenshot()
        XCTAssertEqual(current.id, after.id)
        let remaining = await rig.previews()
        XCTAssertEqual(remaining.map(\.target), [.window(id: 1)])
        await rig.pool.stop()
    }

    func testEvictionProtectsActiveAndMostRecentlyUsedStandby() async throws {
        let rig = try await Rig()
        for id: UInt32 in [2, 3, 4, 5, 2, 6] { try await rig.prepare(id) }
        let remaining = await rig.previews()
        XCTAssertEqual(remaining.map(\.target), [1, 2, 4, 5, 6].map { .window(id: $0) })
        let evicted = try await rig.source(3)
        let closed = await evicted.closed
        XCTAssertTrue(closed)
        let current = try await rig.screenshot()
        XCTAssertEqual(current.jpeg, Data([1]))
        await rig.pool.stop()
    }

    func testLostStandbyIsRemovedAndLostActiveClosesWholeLease() async throws {
        let rig = try await Rig()
        try await rig.prepare(2)
        try await rig.prepare(3)
        let standby = try await rig.source(2)
        await standby.fail()
        try await eventually { await rig.previews().count == 2 }
        let stillActive = await rig.sessions.activeSession()
        XCTAssertEqual(stillActive?.id, rig.id)
        let selected = try await rig.source(1)
        await selected.fail()
        try await eventually { await rig.sessions.activeSession() == nil }
        let remaining = await rig.previews()
        XCTAssertTrue(remaining.isEmpty)
        let third = try await rig.source(3)
        // The lease and frames must be invalidated *before* waiting for
        // the slow hardware teardown of the standby stream.
        try await eventually { await third.closed }
        do {
            _ = try await rig.screenshot()
            XCTFail("A failed stream must not leave the last image actionable")
        } catch { XCTAssertEqual(error as? FrameHubError, .noFrame) }
    }

    func testDisplayDoesNotKeepRecordingWhenLeavingIt() async throws {
        let rig = try await Rig()
        try await rig.pool.prepare(target: .display(id: "10"), sessionID: rig.id)
        try await rig.pool.activate(target: .display(id: "10"), sessionID: rig.id)
        try await rig.switchTo(1)
        let previews = await rig.previews()
        XCTAssertEqual(previews.map(\.target), [.window(id: 1)])
        let display = try await rig.source(10)
        let closed = await display.closed
        XCTAssertTrue(closed)
        await rig.pool.stop()
    }

    func testStopWhileWaitingForFirstFrameCannotRestartRelay() async throws {
        let rig = try await Rig()
        let pending = Task { try await rig.prepare(88) }
        try await eventually { await rig.sources.find(88) != nil }
        await rig.pool.stop()
        do {
            try await pending.value
            XCTFail("Stop must cancel a window being prepared")
        } catch { XCTAssertEqual(error as? SessionError, .notFound) }
        let late = try await rig.source(88)
        await late.send(88)
        let previews = await rig.previews()
        XCTAssertTrue(previews.isEmpty)
        do {
            _ = try await rig.screenshot()
            XCTFail("Late callback after stop must not be revived")
        } catch { XCTAssertEqual(error as? FrameHubError, .noFrame) }
    }

    func testDelayedPublishAndPendingScreenshotCannotCrossGeneration() async throws {
        let hub = FrameHub()
        let first = UUID()
        let second = UUID()
        await hub.openSession("same")
        let initial = FakeSource.frame(1)
        try await hub.attachSource(first, sessionID: "same", initial: initial)
        let waiting = Task {
            try await hub.frame(after: initial.capturedAtMonotonicNanoseconds, sessionID: "same", maxLongEdge: 1024)
        }
        try await Task.sleep(for: .milliseconds(25))
        await hub.detachSource(first, sessionID: "same")
        try await hub.attachSource(second, sessionID: "same", initial: FakeSource.frame(2))
        await hub.publish(FakeSource.frame(3), sessionID: "same", generation: first)
        let latest = try await hub.latestFrame(for: "same", maxLongEdge: 1024)
        XCTAssertEqual(latest.jpeg, Data([2]))
        do {
            _ = try await waiting.value
            XCTFail("An earlier wait cannot return the new window's frame")
        } catch { XCTAssertEqual(error as? SessionError, .notFound) }
    }

    func testContentRectFitsRetinaDownscaleAndLetterboxedResize() {
        let bounds = ScreenRect(x: -800, y: 0, width: 1600, height: 1000)
        let nativeRect = ScreenRect(x: 0, y: 0, width: 3200, height: 2000)
        let downscaled = CaptureFrameGeometry.surfaceContentRect(reported: nativeRect, bounds: bounds, width: 2048, height: 1280)
        XCTAssertEqual(downscaled, ScreenRect(x: 0, y: 0, width: 2048, height: 1280))
        let resized = CaptureFrameGeometry.surfaceContentRect(reported: nil, bounds: bounds, width: 1200, height: 1000)
        XCTAssertEqual(resized, ScreenRect(x: 0, y: 125, width: 1200, height: 750))
        let actual = ScreenRect(x: 0, y: 120, width: 1200, height: 750)
        let trusted = CaptureFrameGeometry.surfaceContentRect(reported: actual, bounds: bounds, width: 1200, height: 1000)
        XCTAssertEqual(trusted, actual)
    }

    private func eventually(_ condition: () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for capture relay")
    }
}

private struct Rig: Sendable {
    let id: String
    let sources: SourceLog
    let sessions: SessionManager
    let hub: FrameHub
    let pool: WindowCapturePool

    init() async throws {
        let sources = SourceLog()
        self.sources = sources
        sessions = SessionManager()
        hub = FrameHub()
        pool = WindowCapturePool(frameHub: hub, sessions: sessions) { FakeSource(hub: $0, log: sources) }
        let session = try await sessions.openSession(clientID: "agent", clientName: "Agent", scope: .control,
                                                     title: "Pool", target: .window(id: 1))
        id = session.id
        await hub.openSession(id)
        try await pool.start(target: session.target, sessionID: id)
    }

    func prepare(_ window: UInt32) async throws {
        try await pool.prepare(target: .window(id: window), sessionID: id)
    }

    func switchTo(_ window: UInt32) async throws {
        try await prepare(window)
        await pool.pauseForwarding()
        await hub.closeSession(id)
        await hub.openSession(id)
        try await pool.activate(target: .window(id: window), sessionID: id)
    }

    func screenshot() async throws -> FrameSnapshot { try await hub.latestFrame(for: id, maxLongEdge: 2048) }
    func previews() async -> [WindowPreview] { await pool.previews(sessionID: id) }
    func source(_ key: UInt32) async throws -> FakeSource {
        let source = await sources.find(key)
        return try XCTUnwrap(source)
    }
}

private actor SourceLog {
    var entries: [UInt32: FakeSource] = [:]
    var count = 0
    func register(_ value: FakeSource, for key: UInt32) { entries[key] = value; count += 1 }
    func find(_ key: UInt32) -> FakeSource? { entries[key] }
}

private actor FakeSource: WindowCaptureSource {
    let hub: FrameHub
    private weak var log: SourceLog?
    private var id = ""
    var closed = false
    var rate = 0

    init(hub: FrameHub, log: SourceLog) {
        self.hub = hub
        self.log = log
    }

    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int,
               maxLongEdge: Int, jpegQuality: Double) async throws {
        let key: UInt32
        switch target {
        case .browserTab: throw BrowserError.wrongSession
        case .window(let window): key = window
        case .display(let display): key = UInt32(display) ?? 0
        }
        rate = framesPerSecond
        id = sessionID
        await log?.register(self, for: key)
        if key == 99 { throw ScreenCaptureError.targetNotFound }
        if key != 88 { await send(UInt8(key)) }
    }

    func send(_ marker: UInt8) async { await hub.publish(Self.frame(marker), sessionID: id) }
    func fail() async { await hub.closeSession(id) }
    func setFrameRate(_ framesPerSecond: Int) { rate = framesPerSecond }
    func isStillAvailable() -> Bool { !closed }
    func stop() { closed = true }

    static func frame(_ marker: UInt8) -> FrameSnapshot {
        FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                      pixelWidth: 8, pixelHeight: 8, logicalBounds: ScreenRect(x: 0, y: 0, width: 8, height: 8),
                      jpeg: Data([marker]))
    }
}
