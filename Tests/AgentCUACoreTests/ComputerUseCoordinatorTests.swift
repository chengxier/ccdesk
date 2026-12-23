import XCTest
@testable import AgentCUACore

final class ComputerUseCoordinatorTests: XCTestCase {
    func testCaptureFailureAfterFirstFrameCannotReturnClosedSession() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        let frames = FrameHub()
        let capture = FakeCapture(frameHub: frames)
        let coordinator = makeCoordinator(sessions: sessions, clients: clients, capture: capture, frameHub: frames)
        let gate = OpenRecordGate()
        await coordinator.setBeforeOpenRecordForTesting { await gate.wait() }
        let task = Task { try await coordinator.openSession(client: ClientDescriptor(id: "agent", name: "Agent", scope: .control),
                                                            title: "Capture fails", target: .display(id: "main")) }
        for _ in 0..<100 {
            if await gate.entered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let entered = await gate.entered
        XCTAssertTrue(entered)
        await sessions.stopActiveSession()
        await gate.release()
        do {
            _ = try await task.value
            XCTFail("opening must not return a session that failed during startup")
        } catch let error as SessionError {
            XCTAssertEqual(error, .notFound)
        }
        let counts = await capture.counts()
        XCTAssertEqual(counts.stops, 1)
    }

    func testStopDuringCaptureStartupStopsCaptureOnce() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        let frames = FrameHub()
        let capture = PausedStartupCapture(frameHub: frames)
        let coordinator = makeCoordinator(sessions: sessions, clients: clients, capture: capture, frameHub: frames)
        let task = Task { try await coordinator.openSession(client: ClientDescriptor(id: "agent", name: "Agent", scope: .control),
                                                             title: "Delayed startup", target: .display(id: "main")) }
        for _ in 0..<100 {
            if await capture.started { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let started = await capture.started
        XCTAssertTrue(started)
        await coordinator.stopActiveSession()
        await capture.resume()
        do { _ = try await task.value; XCTFail("Stopped session must not open") }
        catch { XCTAssertEqual(error as? SessionError, .notFound) }
        let active = await sessions.activeSession()
        let stops = await capture.stops
        XCTAssertNil(active)
        XCTAssertEqual(stops, 1)
    }

    func testStopAfterFirstFrameBeforeOpenReturnsReleasesDesktop() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        let frames = FrameHub()
        let capture = FakeCapture(frameHub: frames)
        let coordinator = makeCoordinator(sessions: sessions, clients: clients, capture: capture, frameHub: frames)
        let gate = OpenRecordGate()
        await coordinator.setBeforeOpenRecordForTesting { await gate.wait() }
        let task = Task { try await coordinator.openSession(client: ClientDescriptor(id: "agent", name: "Agent", scope: .control),
                                                             title: "Delayed", target: .display(id: "main")) }
        for _ in 0..<100 {
            if await gate.entered { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let entered = await gate.entered
        XCTAssertTrue(entered)
        await coordinator.stopActiveSession()
        await gate.release()
        do { _ = try await task.value; XCTFail("Stopped session must not open") }
        catch { XCTAssertEqual(error as? SessionError, .notFound) }
        let active = await sessions.activeSession()
        XCTAssertNil(active)
        let counts = await capture.counts()
        XCTAssertEqual(counts.stops, 1)
    }

    func testOpenAndCloseOwnTheCaptureLifecycle() async throws {
        let sessions = SessionManager()
        let tokenStore = InMemoryTokenStore()
        let clients = ClientRegistry(tokenStore: tokenStore, sessionManager: sessions)
        let frameHub = FrameHub()
        let capture = FakeCapture(frameHub: frameHub)
        let coordinator = makeCoordinator(sessions: sessions, clients: clients, capture: capture, frameHub: frameHub)
        let client = ClientDescriptor(id: "hermes", name: "Hermes", scope: .control)

        let session = try await coordinator.openSession(client: client, title: "Review calendar", target: .display(id: "main"))
        let firstFrame = try await frameHub.latestFrame(for: session.id, maxLongEdge: 1600)
        XCTAssertEqual(firstFrame.pixelWidth, 1)
        let started = await capture.counts()
        XCTAssertEqual(started.starts, 1)
        try await coordinator.closeSession(sessionID: session.id, clientID: client.id)
        let active = await coordinator.activeSession()
        XCTAssertNil(active)
        let stopped = await capture.counts()
        XCTAssertEqual(stopped.stops, 1)
    }

    func testCaptureFailureReleasesTheLease() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        let capture = FakeCapture(failStart: true)
        let coordinator = makeCoordinator(sessions: sessions, clients: clients, capture: capture)

        do {
            _ = try await coordinator.openSession(
                client: ClientDescriptor(id: "dsh", name: "DSH", scope: .control),
                title: "Read screen", target: .display(id: "main")
            )
            XCTFail("capture failure must be reported")
        } catch let error as FakeCaptureError {
            XCTAssertEqual(error, .failed)
        }
        let active = await sessions.activeSession()
        XCTAssertNil(active)
        let stopped = await capture.counts()
        XCTAssertEqual(stopped.stops, 1)
    }

    func testMissingInitialFrameFailsAndReleasesTheLease() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        let capture = FakeCapture()
        let coordinator = makeCoordinator(sessions: sessions, clients: clients, capture: capture)

        do {
            _ = try await coordinator.openSession(
                client: ClientDescriptor(id: "hermes", name: "Hermes", scope: .control),
                title: "Wait for first frame", target: .display(id: "main")
            )
            XCTFail("opening must fail when no first frame arrives")
        } catch let error as FrameHubError {
            XCTAssertEqual(error, .noFrame)
        }
        let active = await sessions.activeSession()
        XCTAssertNil(active)
        let stopped = await capture.counts()
        XCTAssertEqual(stopped.stops, 1)
    }

    func testUserStopAfterOpenCancelsInFlightActionAndRejectsNewOnes() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        let frames = FrameHub()
        let capture = FakeCapture(frameHub: frames)
        let coordinator = makeCoordinator(sessions: sessions, clients: clients, capture: capture, frameHub: frames)
        let client = ClientDescriptor(id: "hermes", name: "Hermes", scope: .control)
        let session = try await coordinator.openSession(client: client, title: "Stop mid-wait",
                                                        target: .display(id: "main"))
        let inFlight = Task {
            try await coordinator.perform(.wait(milliseconds: 500), sessionID: session.id, clientID: client.id)
        }
        try await Task.sleep(for: .milliseconds(60))
        await coordinator.stopActiveSession()
        do {
            _ = try await inFlight.value
            XCTFail("Stop must invalidate an action that is already in flight")
        } catch {}
        do {
            _ = try await coordinator.perform(.wait(milliseconds: 0), sessionID: session.id, clientID: client.id)
            XCTFail("a stopped session must reject new actions")
        } catch let error as SessionError {
            XCTAssertEqual(error, .notFound)
        }
        let active = await coordinator.activeSession()
        XCTAssertNil(active)
        let counts = await capture.counts()
        XCTAssertEqual(counts.stops, 1, "Stop releases capture exactly once")
    }

    private func makeCoordinator(
        sessions: SessionManager,
        clients: ClientRegistry,
        capture: any ScreenCaptureManaging,
        frameHub: FrameHub = FrameHub()
    ) -> ComputerUseCoordinator {
        ComputerUseCoordinator(sessions: sessions, clients: clients, frameHub: frameHub,
                               accessibility: AccessibilityReader(), actionEvents: ActionEventHub(), capture: capture)
    }
}

private actor FakeCapture: ScreenCaptureManaging {
    private let failStart: Bool
    private let frameHub: FrameHub?
    private var starts = 0
    private var stops = 0

    init(failStart: Bool = false, frameHub: FrameHub? = nil) {
        self.failStart = failStart
        self.frameHub = frameHub
    }

    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int,
               maxLongEdge: Int, jpegQuality: Double) async throws {
        starts += 1
        if failStart { throw FakeCaptureError.failed }
        if let frameHub {
            await frameHub.publish(
                FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                              pixelWidth: 1, pixelHeight: 1,
                              logicalBounds: ScreenRect(x: 0, y: 0, width: 1, height: 1), jpeg: Data()),
                sessionID: sessionID
            )
        }
    }

    func stop() { stops += 1 }
    func counts() -> (starts: Int, stops: Int) { (starts, stops) }
}

private enum FakeCaptureError: Error, Equatable { case failed }

private actor OpenRecordGate {
    private(set) var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { entered = true; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}

private actor PausedStartupCapture: ScreenCaptureManaging {
    private let frameHub: FrameHub
    private(set) var started = false
    private(set) var stops = 0
    private var continuation: CheckedContinuation<Void, Never>?
    init(frameHub: FrameHub) { self.frameHub = frameHub }
    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int,
               maxLongEdge: Int, jpegQuality: Double) async throws {
        started = true
        await withCheckedContinuation { continuation = $0 }
        await frameHub.publish(FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
            pixelWidth: 1, pixelHeight: 1, logicalBounds: ScreenRect(x: 0, y: 0, width: 1, height: 1), jpeg: Data()), sessionID: sessionID)
    }
    func resume() { continuation?.resume(); continuation = nil }
    func stop() { stops += 1 }
}
