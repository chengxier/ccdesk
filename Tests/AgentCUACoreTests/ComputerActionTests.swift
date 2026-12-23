import CoreGraphics
import XCTest
@testable import AgentCUACore

final class ComputerActionTests: XCTestCase {
    func testRepeatedFailedMovesAcrossControllerLifetimesRemainIsolated() async throws {
        // The recorded native crash surfaced in failed-pointer cleanup. Exercise
        // that early-failure path with fresh controller lifetimes and no OS input.
        for index in 0..<256 {
            let sessions = SessionManager()
            let session = try await sessions.openSession(clientID: "cleanup-\(index)", clientName: "Test",
                                                         scope: .control, title: "Failed move lifetime",
                                                         target: .display(id: "main"))
            let events = ActionEventHub()
            let stream = await events.events(sessionID: session.id)
            var iterator = stream.makeAsyncIterator()
            let input = NativeInputController(sessions: sessions, frames: FrameHub(), accessibility: AccessibilityReader(),
                                              actionEvents: events, permissionCheck: { false },
                                              pointerHitOverride: {}, pointerMoveOverride: { _ in })
            do {
                _ = try await input.perform(.move(frameID: "unused", x: 10, y: 10, modifiers: []), in: session)
                XCTFail("Permission denial must prevent dispatch")
            } catch let error as InputControllerError {
                XCTAssertEqual(error, .permissionMissing)
            }
            let event = await iterator.next()
            XCTAssertEqual(event?.sessionID, session.id)
            XCTAssertEqual(event?.phase, .failed)
            await input.releaseAll(for: session.id)
            try await sessions.closeSession(session.id, clientID: session.clientID)
            await events.closeSession(session.id)
        }
    }
    func testScrolledElementBoundsStayInsideViewport() {
        let viewport = CGRect(x: 100, y: 300, width: 600, height: 400)
        XCTAssertEqual(AccessibilityReader.visibleBounds(CGRect(x: 100, y: -2000, width: 600, height: 2800), clippedTo: viewport), viewport)
        XCTAssertNil(AccessibilityReader.visibleBounds(CGRect(x: 100, y: -2000, width: 600, height: 100), clippedTo: viewport))
    }

    func testReadableTextValuesExcludePasswordFields() {
        XCTAssertTrue(AccessibilityReader.canReadTextValue(role: "AXTextArea", subrole: ""))
        XCTAssertTrue(AccessibilityReader.canReadTextValue(role: "AXTextField", subrole: "AXSearchField"))
        XCTAssertFalse(AccessibilityReader.canReadTextValue(role: "AXTextField", subrole: "AXSecureTextField"))
        XCTAssertFalse(AccessibilityReader.canReadTextValue(role: "AXSecureTextField", subrole: ""))
        XCTAssertFalse(AccessibilityReader.canReadTextValue(role: "AXButton", subrole: ""))
    }

    func testTextDispatchDoesNotBundleIndependentCharacters() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(clientID: "test", clientName: "Test", scope: .control,
                                                     title: "Text compatibility", target: .display(id: "main"))
        let dispatch = TextDispatchCounter()
        let input = NativeInputController(sessions: sessions, frames: FrameHub(), accessibility: AccessibilityReader(),
                                          actionEvents: ActionEventHub(), permissionCheck: { true },
                                          pointerHitOverride: {}, pointerMoveOverride: { _ in },
                                          textDispatchOverride: { dispatch.record() })
        _ = try await input.perform(.typeText("9*7😀"), in: session)
        XCTAssertEqual(dispatch.count, 4, "Each scalar needs its own event; a surrogate pair must stay together")
    }

    func testForegroundWaitResumesOnlyWhenFocusReturns() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(clientID: "test", clientName: "Test", scope: .control,
                                                     title: "Focus wait", target: .display(id: "main"), delivery: .foreground)
        let focus = PointerDispatchRecorder()
        let polled = PointerDispatchRecorder()
        let dispatch = TextDispatchCounter()
        let input = NativeInputController(sessions: sessions, frames: FrameHub(), accessibility: AccessibilityReader(),
                                          actionEvents: ActionEventHub(), permissionCheck: { true },
                                          pointerHitOverride: {}, pointerMoveOverride: { _ in },
                                          textDispatchOverride: { dispatch.record() },
                                          focusCheck: { _ in polled.record(); return focus.wasCalled() })
        let task = Task { try await input.perform(.typeText("1"), in: session) }
        for _ in 0..<50 where !polled.wasCalled() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(polled.wasCalled())
        XCTAssertEqual(dispatch.count, 0)
        focus.record()
        _ = try await task.value
        XCTAssertEqual(dispatch.count, 1)
    }

    func testStopWhileTextChunkIsSuspendedPreventsTyping() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(clientID: "test", clientName: "Test", scope: .control,
                                                     title: "Delayed text", target: .display(id: "main"))
        let gate = DelayedPointerHitGate()
        let dispatch = PointerDispatchRecorder()
        let input = NativeInputController(sessions: sessions, frames: FrameHub(), accessibility: AccessibilityReader(),
                                          actionEvents: ActionEventHub(), permissionCheck: { true },
                                          pointerHitOverride: {}, pointerMoveOverride: { _ in },
                                          textChunkWaitOverride: { await gate.wait() },
                                          textDispatchOverride: { dispatch.record() })
        let task = Task { try await input.perform(.typeText("text that must not be typed"), in: session) }
        await gate.waitUntilEntered()
        try await sessions.closeSession(session.id, clientID: session.clientID)
        await input.releaseAll(for: session.id)
        await gate.resume()
        do { _ = try await task.value; XCTFail("Stopped text must fail") } catch {}
        XCTAssertFalse(dispatch.wasCalled())
    }

    func testStopDuringPointerHitCheckPreventsDispatch() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(clientID: "test", clientName: "Test", scope: .control,
                                                     title: "Delayed hit check", target: .display(id: "main"))
        let frames = FrameHub()
        await frames.openSession(session.id)
        let frame = FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                  pixelWidth: 800, pixelHeight: 600,
                                  logicalBounds: ScreenRect(x: 0, y: 0, width: 800, height: 600), jpeg: Data())
        await frames.publish(frame, sessionID: session.id)
        _ = try await frames.latestFrame(for: session.id, maxLongEdge: 800)
        let gate = DelayedPointerHitGate()
        let dispatch = PointerDispatchRecorder()
        let events = ActionEventHub()
        let stream = await events.events(sessionID: session.id)
        var iterator = stream.makeAsyncIterator()
        let input = NativeInputController(sessions: sessions, frames: frames, accessibility: AccessibilityReader(),
                                          actionEvents: events, permissionCheck: { true },
                                          pointerHitOverride: { await gate.wait() },
                                          pointerMoveOverride: { _ in dispatch.record() })
        let task = Task { try await input.perform(.move(frameID: frame.id, x: 100, y: 100), in: session) }
        let startedEvent = await iterator.next()
        let started = try XCTUnwrap(startedEvent)
        await gate.waitUntilEntered()
        try await sessions.closeSession(session.id, clientID: session.clientID)
        await input.releaseAll(for: session.id)
        await gate.resume()
        do {
            _ = try await task.value
            XCTFail("A stopped action must not return a dispatch receipt")
        } catch {}
        let outcomeEvent = await iterator.next()
        let outcome = try XCTUnwrap(outcomeEvent)
        XCTAssertEqual(started.phase, .started)
        XCTAssertEqual(outcome.phase, .failed)
        XCTAssertEqual(started.actionID, outcome.actionID)
        XCTAssertFalse(dispatch.wasCalled())
    }

    func testPointerDispatchProceedsAfterHitCheckWhenSessionRemainsActive() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(clientID: "test", clientName: "Test", scope: .control,
                                                     title: "Delayed hit check", target: .display(id: "main"))
        let frames = FrameHub()
        await frames.openSession(session.id)
        let frame = FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                  pixelWidth: 800, pixelHeight: 600,
                                  logicalBounds: ScreenRect(x: 0, y: 0, width: 800, height: 600), jpeg: Data())
        await frames.publish(frame, sessionID: session.id)
        _ = try await frames.latestFrame(for: session.id, maxLongEdge: 800)
        let gate = DelayedPointerHitGate()
        let dispatch = PointerDispatchRecorder()
        let input = NativeInputController(sessions: sessions, frames: frames, accessibility: AccessibilityReader(),
                                          actionEvents: ActionEventHub(), permissionCheck: { true },
                                          pointerHitOverride: { await gate.wait() },
                                          pointerMoveOverride: { _ in dispatch.record() })
        let task = Task { try await input.perform(.move(frameID: frame.id, x: 100, y: 100), in: session) }
        await gate.waitUntilEntered()
        XCTAssertFalse(dispatch.wasCalled())
        await gate.resume()
        _ = try await task.value
        XCTAssertTrue(dispatch.wasCalled())
        try await sessions.closeSession(session.id, clientID: session.clientID)
    }
    func testWindowFallbackRejectsSameAppWindowOverPointerRegion() {
        let overlay = ScreenRect(x: 100, y: 100, width: 66, height: 20)
        let target = ScreenRect(x: 100, y: 100, width: 230, height: 408)
        let windows: [AccessibilityReader.WindowOrderEntry] = [
            .init(windowID: 99, ownerPID: 7, layer: 5, bounds: target),
            .init(windowID: 11, ownerPID: 8, layer: 0, bounds: target),
            .init(windowID: 20, ownerPID: 7, layer: 0, bounds: overlay),
            .init(windowID: 12, ownerPID: 7, layer: 0, bounds: target),
            .init(windowID: 13, ownerPID: 7, layer: 0, bounds: target),
        ]
        let unobstructed = ScreenRect(x: 200, y: 300, width: 1, height: 1)
        let covered = ScreenRect(x: 120, y: 110, width: 1, height: 1)
        let dragAcross = ScreenRect(x: 120, y: 110, width: 100, height: 200)
        XCTAssertTrue(AccessibilityReader.targetUnobstructed(12, ownerPID: 7, pointerRegion: unobstructed, orderedWindows: windows))
        XCTAssertFalse(AccessibilityReader.targetUnobstructed(12, ownerPID: 7, pointerRegion: covered, orderedWindows: windows))
        XCTAssertFalse(AccessibilityReader.targetUnobstructed(12, ownerPID: 7, pointerRegion: dragAcross, orderedWindows: windows))
        XCTAssertFalse(AccessibilityReader.targetUnobstructed(13, ownerPID: 7, pointerRegion: unobstructed, orderedWindows: windows))
        XCTAssertTrue(AccessibilityReader.targetUnobstructed(12, ownerPID: 7, pointerRegion: nil, orderedWindows: windows))
        XCTAssertFalse(AccessibilityReader.targetUnobstructed(12, ownerPID: 7, pointerRegion: nil, orderedWindows: []))
        let unknownBounds: [AccessibilityReader.WindowOrderEntry] = [
            .init(windowID: 20, ownerPID: 7, layer: 0, bounds: nil),
            .init(windowID: 12, ownerPID: 7, layer: 0, bounds: target),
        ]
        XCTAssertFalse(AccessibilityReader.targetUnobstructed(12, ownerPID: 7, pointerRegion: unobstructed, orderedWindows: unknownBounds))
    }

    func testFailedDragMoveAndReleaseDoNotLeaveMouseButtonsHeld() {
        let held: [MouseButton] = [.left, .right]
        XCTAssertEqual(NativeInputController.buttonsToReleaseAfterFailure(
            .move(frameID: "expired", x: 1, y: 2), held: held), held)
        XCTAssertEqual(NativeInputController.buttonsToReleaseAfterFailure(
            .mouseUp(frameID: "expired", x: 1, y: 2, button: .left), held: held), [.left])
        XCTAssertEqual(NativeInputController.buttonsToReleaseAfterFailure(
            .mouseUpAtCursor(button: .middle), held: held), [])
        XCTAssertEqual(NativeInputController.buttonsToReleaseAfterFailure(
            .wait(milliseconds: 1), held: held), [])
    }

    func testWindowPointerEventsArePostedToTheTargetProcess() {
        // A window lease owns a pid: posting pointer events to the system stream
        // would move the user's real cursor and could hit whatever is on top.
        XCTAssertEqual(NativeInputEventRouter.route(for: .pointer, targetPID: pid_t(42)), .process(pid_t(42)))
    }

    func testPointerEventsWithoutATargetProcessKeepTheSystemStream() {
        XCTAssertEqual(NativeInputEventRouter.route(for: .pointer, targetPID: nil), .system)
        XCTAssertEqual(NativeInputEventRouter.route(for: .pointer, targetPID: pid_t(0)), .system)
    }

    func testWindowKeyboardEventsRemainTargetedToTheSelectedProcess() {
        XCTAssertEqual(NativeInputEventRouter.route(for: .keyboard, targetPID: pid_t(42)), .process(pid_t(42)))
    }

    func testCoordinateAccessibilityPressRequiresAPressableControl() {
        XCTAssertTrue(AccessibilityReader.canPressCoordinateHitTest(role: "AXButton", actions: ["AXPress"]))
        XCTAssertFalse(AccessibilityReader.canPressCoordinateHitTest(role: "AXTextField", actions: ["AXPress"]))
        XCTAssertFalse(AccessibilityReader.canPressCoordinateHitTest(role: "AXButton", actions: ["AXShowMenu"]))
    }

    func testComputerActionCodableRoundTrip() throws {
        let actions: [ComputerAction] = [
            .click(elementRef: "snapshot.1"),
            .clickPoint(frameID: "frame", x: 12, y: 34),
            .clickAtCursor(button: .right, clickCount: 2, modifiers: ["shift"]),
            .move(frameID: "frame", x: 4, y: 8),
            .typeText("hello"),
            .pressKey("cmd+shift+t"),
            .pressKey("ArrowLeft", repeatCount: 3),
            .holdKey("super", milliseconds: 250),
            .scroll(frameID: "frame", x: 1, y: 2, deltaX: 0, deltaY: -300),
            .scrollAtCursor(direction: .down, amount: 3, modifiers: ["ctrl"]),
            .drag(frameID: "frame", fromX: 1, fromY: 2, toX: 3, toY: 4, modifiers: ["shift"]),
            .mouseDownAtCursor(), .mouseUpAtCursor(),
            .wait(milliseconds: 30),
        ]
        for action in actions {
            let encoded = try JSONEncoder().encode(action)
            XCTAssertEqual(try JSONDecoder().decode(ComputerAction.self, from: encoded), action)
        }
    }

    func testVisualKindComesFromActionTypeAndHeldMovementIsDrag() {
        XCTAssertEqual(ComputerAction.click(elementRef: "button").visualKind(), .click)
        XCTAssertEqual(ComputerAction.move(frameID: "frame", x: 1, y: 2).visualKind(), .move)
        XCTAssertEqual(ComputerAction.move(frameID: "frame", x: 1, y: 2).visualKind(isDragging: true), .drag)
        XCTAssertEqual(ComputerAction.typeText("hello").visualKind(), .type)
        XCTAssertEqual(ComputerAction.holdKey("shift", milliseconds: 100).visualKind(), .key)
        XCTAssertEqual(ComputerAction.scrollAtCursor(direction: .down, amount: 1).visualKind(), .scroll)
        XCTAssertEqual(ComputerAction.mouseDownAtCursor().visualKind(), .hold)
        XCTAssertEqual(ComputerAction.mouseUpAtCursor().visualKind(), .release)
        XCTAssertEqual(ComputerAction.wait(milliseconds: 1).visualKind(), .wait)
    }

    func testWaitPublishesStartedAndCompletedActionEvents() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(
            clientID: "test", clientName: "Test", scope: .control,
            title: "Action lifecycle", target: .display(id: "main")
        )
        let events = ActionEventHub()
        let stream = await events.events(sessionID: session.id)
        var iterator = stream.makeAsyncIterator()
        let input = NativeInputController(sessions: sessions, frames: FrameHub(),
                                          accessibility: AccessibilityReader(), actionEvents: events)

        let actionTask = Task { try await input.perform(.wait(milliseconds: 30), in: session) }
        let startedEvent = await iterator.next()
        let completedEvent = await iterator.next()
        let started = try XCTUnwrap(startedEvent)
        let completed = try XCTUnwrap(completedEvent)
        _ = try await actionTask.value

        XCTAssertEqual(started.phase, .started)
        XCTAssertEqual(completed.phase, .completed)
        XCTAssertEqual(started.actionID, completed.actionID)
        XCTAssertLessThan(started.emittedAtMonotonicNanoseconds, completed.emittedAtMonotonicNanoseconds)
    }

    func testWaitPublishesFailedEventWhenSessionClosesDuringAction() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(
            clientID: "test", clientName: "Test", scope: .control,
            title: "Failed action lifecycle", target: .display(id: "main")
        )
        let events = ActionEventHub()
        let stream = await events.events(sessionID: session.id)
        var iterator = stream.makeAsyncIterator()
        let input = NativeInputController(sessions: sessions, frames: FrameHub(),
                                          accessibility: AccessibilityReader(), actionEvents: events)

        let actionTask = Task { try await input.perform(.wait(milliseconds: 300), in: session) }
        let startedEvent = await iterator.next()
        let started = try XCTUnwrap(startedEvent)
        try await sessions.closeSession(session.id, clientID: session.clientID)
        let failedEvent = await iterator.next()
        let failed = try XCTUnwrap(failedEvent)

        do {
            _ = try await actionTask.value
            XCTFail("the wait should fail after its session closes")
        } catch {}

        XCTAssertEqual(started.phase, .started)
        XCTAssertEqual(failed.phase, .failed)
        XCTAssertEqual(started.actionID, failed.actionID)
    }

    func testReleaseAllCancelsAnInFlightActionBeforeItCanReportSuccess() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(
            clientID: "test", clientName: "Test", scope: .control,
            title: "Stop action lifecycle", target: .display(id: "main")
        )
        let events = ActionEventHub()
        let stream = await events.events(sessionID: session.id)
        var iterator = stream.makeAsyncIterator()
        let input = NativeInputController(sessions: sessions, frames: FrameHub(),
                                          accessibility: AccessibilityReader(), actionEvents: events)

        let actionTask = Task { try await input.perform(.wait(milliseconds: 300), in: session) }
        let startedEvent = await iterator.next()
        let started = try XCTUnwrap(startedEvent)
        await input.releaseAll(for: session.id)
        let outcomeEvent = await iterator.next()
        let outcome = try XCTUnwrap(outcomeEvent)

        do {
            _ = try await actionTask.value
            XCTFail("Stop must invalidate an action that is suspended in a wait")
        } catch {}

        XCTAssertEqual(started.phase, .started)
        XCTAssertEqual(outcome.phase, .failed)
        XCTAssertEqual(started.actionID, outcome.actionID)
    }

    func testCancelledOptionalFinalFrameDoesNotEraseSuccessfulBatchReceipts() async throws {
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Cancelled final frame", target: .display(id: "main"))
        let task = Task {
            try await ActionBatchRunner.execute(
                [.pressKey("a")], in: session, using: FakeInputController(failureAt: 99),
                frameHub: FrameHub(), includeFinalFrame: true
            )
        }

        try await Task.sleep(for: .milliseconds(80))
        task.cancel()
        let result = try await task.value

        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.steps.count, 1)
        XCTAssertNil(result.finalFrame)
        XCTAssertNotNil(result.finalFrameWarning)
    }

    func testKeyChordAndInputBoundsAreValidatedBeforeDispatch() throws {
        let chord = try ActionPolicy.parse("cmd+shift+t")
        XCTAssertEqual(chord.keyCode, 17)
        XCTAssertThrowsError(try ActionPolicy.validate(.pressKey("cmd+unmapped")))
        XCTAssertNoThrow(try ActionPolicy.validate(.wait(milliseconds: 300_000)))
        XCTAssertThrowsError(try ActionPolicy.validate(.wait(milliseconds: 300_001)))
        XCTAssertThrowsError(try ActionPolicy.validate(.scroll(frameID: "frame", x: 1, y: 1, deltaX: .infinity, deltaY: 0)))
        XCTAssertThrowsError(try ActionPolicy.validate(.clickPoint(frameID: "frame", x: .nan, y: 1)))
        XCTAssertNoThrow(try ActionPolicy.validate(.clickAtCursor(button: .middle, clickCount: 3, modifiers: ["super"])))
        XCTAssertThrowsError(try ActionPolicy.validate(.clickAtCursor(clickCount: 4)))
        XCTAssertNoThrow(try ActionPolicy.validate(.pressKey("ArrowLeft", repeatCount: 100)))
        XCTAssertThrowsError(try ActionPolicy.validate(.pressKey("Tab", repeatCount: 101)))
        XCTAssertNoThrow(try ActionPolicy.validate(.holdKey("cmd", milliseconds: 300_000)))
        XCTAssertThrowsError(try ActionPolicy.validate(.holdKey("cmd", milliseconds: 300_001)))
        XCTAssertThrowsError(try ActionPolicy.validate(.scrollAtCursor(direction: .up, amount: .infinity)))
    }

    func testStaleFrameIsRejectedBeforeAnyNativeEvent() async throws {
        let sessions = SessionManager()
        let session = try await sessions.openSession(
            clientID: "test", clientName: "Test", scope: .control,
            title: "No event test", target: .display(id: "main")
        )
        let frames = FrameHub()
        let events = ActionEventHub()
        let stream = await events.events(sessionID: session.id)
        var iterator = stream.makeAsyncIterator()
        let input = NativeInputController(sessions: sessions, frames: frames,
                                          accessibility: AccessibilityReader(), actionEvents: events)
        do {
            _ = try await input.perform(.clickPoint(frameID: "expired", x: 1, y: 1), in: session)
            XCTFail("input must reject a missing frame before creating a CGEvent")
        } catch let error as FrameHubError {
            XCTAssertEqual(error, .staleFrame)
        }
        let event = await iterator.next()
        XCTAssertEqual(event?.phase, .failed)
        XCTAssertEqual(event?.kind, .click)
    }

    func testBatchStopsAfterFirstFailureAndMarksRemainingActionsUnexecuted() async throws {
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Batch", target: .display(id: "main"))
        let fake = FakeInputController(failureAt: 1)
        let result = try await ActionBatchRunner.execute(
            [.pressKey("a"), .pressKey("b"), .pressKey("c")],
            in: session, using: fake, frameHub: FrameHub(), includeFinalFrame: false
        )
        XCTAssertEqual(result.failedIndex, 1)
        XCTAssertEqual(result.steps.map(\.notExecuted), [false, false, true])
        let callCount = await fake.callCount()
        XCTAssertEqual(callCount, 2)
    }

    func testBatchRejectsForegroundOverrideBeforeDispatchingFirstAction() async throws {
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "No escalation", target: .window(id: 1))
        let fake = FakeInputController(failureAt: 99)
        do {
            _ = try await ActionBatchRunner.execute(
                [.pressKey("a"), .pressKey("b")], in: session, using: fake, frameHub: FrameHub(),
                includeFinalFrame: false, deliveries: [nil, .foreground])
            XCTFail("Foreground override should fail during preflight")
        } catch InputControllerError.backgroundUnavailable { }
        let count = await fake.callCount()
        XCTAssertEqual(count, 0)
    }

    func testBatchStopsOnReadbackMismatchAndKeepsReceipt() async throws {
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Readback", target: .window(id: 1))
        let fake = FakeInputController(failureAt: 99, mismatchAt: 1)
        let result = try await ActionBatchRunner.execute(
            [.pressKey("a"), .pressKey("b"), .pressKey("return")],
            in: session, using: fake, frameHub: FrameHub(), includeFinalFrame: false)
        XCTAssertEqual(result.failedIndex, 1)
        XCTAssertEqual(result.steps.map(\.notExecuted), [false, false, true])
        XCTAssertEqual(result.steps[1].receipt?.effect, .mismatch)
        let count = await fake.callCount()
        XCTAssertEqual(count, 2)
    }

    func testBatchReleasesHeldMouseButtonAfterFailureAndReportsIt() async throws {
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Batch cleanup", target: .display(id: "main"))
        let fake = BatchCleanupInputController()
        let result = try await ActionBatchRunner.execute(
            [.mouseDownAtCursor(), .pressKey("a")],
            in: session, using: fake, frameHub: FrameHub(), includeFinalFrame: false
        )

        XCTAssertEqual(result.failedIndex, 1)
        XCTAssertEqual(result.autoReleasedMouseButtons, [.left])
        let cleanup = await fake.cleanupState()
        XCTAssertTrue(cleanup.didFinish)
        XCTAssertTrue(cleanup.didEnd)
    }

    func testBatchFinalScreenshotWaitsForAPostActionCaptureFrame() async throws {
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Final frame", target: .display(id: "main"))
        let frames = FrameHub()
        let sessionID = session.id
        await frames.openSession(sessionID)
        await frames.publish(makeFrame(timestamp: DispatchTime.now().uptimeNanoseconds), sessionID: sessionID)
        let input = FramePublishingInputController(frameHub: frames, sessionID: sessionID)

        let result = try await ActionBatchRunner.execute(
            [.pressKey("a")], in: session, using: input, frameHub: frames, includeFinalFrame: true
        )

        let completedAt = await input.actionCompletedAt()
        let actionCompletedAt = try XCTUnwrap(completedAt)
        let finalFrame = try XCTUnwrap(result.finalFrame)
        XCTAssertNil(result.finalFrameWarning)
        XCTAssertGreaterThanOrEqual(finalFrame.capturedAtMonotonicNanoseconds - actionCompletedAt,
                                    UInt64(ActionBatchRunner.finalFrameMinimumRenderDelayMilliseconds) * 1_000_000)
    }

    private func makeFrame(timestamp: UInt64) -> FrameSnapshot {
        FrameSnapshot(capturedAtMonotonicNanoseconds: timestamp, pixelWidth: 10, pixelHeight: 10,
                      logicalBounds: ScreenRect(x: 0, y: 0, width: 10, height: 10), jpeg: Data([1]))
    }
}

private actor FakeInputController: InputController {
    private let failureAt: Int
    private var calls = 0

    private let mismatchAt: Int?
    init(failureAt: Int, mismatchAt: Int? = nil) {
        self.failureAt = failureAt
        self.mismatchAt = mismatchAt
    }

    func perform(_ action: ComputerAction, in session: AgentSession) throws -> ActionReceipt {
        defer { calls += 1 }
        if calls == failureAt { throw FakeInputError.expected }
        return ActionReceipt(actionID: "\(calls)", frameID: nil, resolvedScreenPoint: nil,
                             completedAtMonotonicNanoseconds: UInt64(calls),
                             effect: calls == mismatchAt ? .mismatch : .unknown)
    }

    func callCount() -> Int { calls }
}

private actor BatchCleanupInputController: InputController {
    private var calls = 0
    private var didFinish = false
    private var didEnd = false

    func beginBatch(in session: AgentSession) throws -> String? { "batch-token" }

    func perform(_ action: ComputerAction, in session: AgentSession, batchID: String?) throws -> ActionReceipt {
        defer { calls += 1 }
        if calls == 1 { throw FakeInputError.expected }
        return ActionReceipt(actionID: "action-\(calls)", frameID: nil, resolvedScreenPoint: nil,
                             completedAtMonotonicNanoseconds: UInt64(calls))
    }

    func finishBatch(in session: AgentSession, batchID: String?) -> [MouseButton] {
        didFinish = true
        return [.left]
    }

    func endBatch(in session: AgentSession, batchID: String?) { didEnd = true }

    func cleanupState() -> (didFinish: Bool, didEnd: Bool) { (didFinish, didEnd) }

    func perform(_ action: ComputerAction, in session: AgentSession) throws -> ActionReceipt {
        ActionReceipt(actionID: "unused", frameID: nil, resolvedScreenPoint: nil,
                      completedAtMonotonicNanoseconds: 0)
    }
}

private actor FramePublishingInputController: InputController {
    private let frameHub: FrameHub
    private let sessionID: String
    private var completedAt: UInt64?

    init(frameHub: FrameHub, sessionID: String) {
        self.frameHub = frameHub
        self.sessionID = sessionID
    }

    func perform(_ action: ComputerAction, in session: AgentSession) async throws -> ActionReceipt {
        let actionTime = DispatchTime.now().uptimeNanoseconds
        completedAt = actionTime
        Task {
            for index in 0..<35 {
                try? await Task.sleep(for: .milliseconds(20))
                let frame = FrameSnapshot(id: "render-\(index)",
                                          capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                          pixelWidth: 10, pixelHeight: 10,
                                          logicalBounds: ScreenRect(x: 0, y: 0, width: 10, height: 10), jpeg: Data([1]))
                await frameHub.publish(frame, sessionID: sessionID)
            }
        }
        return ActionReceipt(actionID: "action", frameID: nil, resolvedScreenPoint: nil,
                             completedAtMonotonicNanoseconds: actionTime)
    }

    func actionCompletedAt() -> UInt64? { completedAt }
}

private final class PointerDispatchRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var called = false
    func record() { lock.lock(); defer { lock.unlock() }; called = true }
    func wasCalled() -> Bool { lock.lock(); defer { lock.unlock() }; return called }
}

private actor DelayedPointerHitGate {
    private var entered = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var resumeWaiter: CheckedContinuation<Void, Never>?

    func wait() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        await withCheckedContinuation { resumeWaiter = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiter = $0 }
    }

    func resume() {
        resumeWaiter?.resume()
        resumeWaiter = nil
    }
}

private enum FakeInputError: Error { case expected }

private final class TextDispatchCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func record() { lock.lock(); defer { lock.unlock() }; value += 1 }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}
