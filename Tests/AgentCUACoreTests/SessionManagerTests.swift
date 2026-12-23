import XCTest
@testable import AgentCUACore

final class SessionManagerTests: XCTestCase {
    func testDelayedFailureCannotStopReplacementSession() async throws {
        let manager = SessionManager()
        let old = try await manager.openSession(clientID: "one", clientName: "One", scope: .control,
                                                title: "Old", target: .display(id: "main"))
        try await manager.closeSession(old.id, clientID: old.clientID)
        let replacement = try await manager.openSession(clientID: "two", clientName: "Two", scope: .control,
                                                        title: "New", target: .display(id: "main"))
        await manager.stopSession(ifMatching: old.id)
        let active = await manager.activeSession()
        XCTAssertEqual(active?.id, replacement.id)
        await manager.stopSession(ifMatching: replacement.id)
        let stopped = await manager.activeSession()
        XCTAssertNil(stopped)
    }
    func testOnlyOneSessionOwnsTheDesktopAtATime() async throws {
        let manager = SessionManager()
        let first = try await manager.openSession(
            clientID: "hermes", clientName: "Hermes", scope: .control,
            title: "Open calendar", target: .display(id: "main")
        )

        do {
            _ = try await manager.openSession(
                clientID: "control-agent", clientName: "Control Agent", scope: .control,
                title: "Inspect document", target: .display(id: "main")
            )
            XCTFail("a second session must not steal the active desktop")
        } catch let error as SessionError {
            XCTAssertEqual(error, .busy(activeTitle: "Open calendar"))
        }

        try await manager.closeSession(first.id, clientID: "hermes")
        let next = try await manager.openSession(
            clientID: "control-agent", clientName: "Control Agent", scope: .control,
            title: "Inspect document", target: .display(id: "main")
        )
        XCTAssertEqual(next.clientName, "Control Agent")
    }

    func testObserveOnlySessionCannotControlTheDesktop() async throws {
        let manager = SessionManager()
        let session = try await manager.openSession(
            clientID: "observer", clientName: "Observer", scope: .observe,
            title: "Read screen", target: .display(id: "main")
        )

        do {
            _ = try await manager.requireActiveSession(session.id, clientID: "observer", needsControl: true)
            XCTFail("observe-only session must reject input")
        } catch let error as SessionError {
            XCTAssertEqual(error, .controlNotGranted)
        }
        _ = try await manager.requireActiveSession(session.id, clientID: "observer", needsControl: false)
    }

    func testSessionCannotBeUsedByAnotherClientAndStopReleasesLease() async throws {
        let manager = SessionManager()
        let session = try await manager.openSession(
            clientID: "hermes", clientName: "Hermes", scope: .control,
            title: "Task", target: .display(id: "main")
        )
        do {
            _ = try await manager.requireActiveSession(session.id, clientID: "dsh", needsControl: false)
            XCTFail("session must be bound to its paired client")
        } catch let error as SessionError {
            XCTAssertEqual(error, .notFound)
        }

        await manager.stopActiveSession()
        let active = await manager.activeSession()
        XCTAssertNil(active)
    }

    func testSwitchTargetKeepsLeaseAndBumpsGeneration() async throws {
        let manager = SessionManager()
        let first = try await manager.openSession(
            clientID: "hermes", clientName: "Hermes", scope: .control,
            title: "Move between windows", target: .window(id: 10)
        )
        let switched = try await manager.switchTarget(first.id, clientID: "hermes", target: .window(id: 20))
        XCTAssertEqual(switched.id, first.id)
        XCTAssertEqual(switched.target, .window(id: 20))
        XCTAssertEqual(switched.targetGeneration, first.targetGeneration + 1)
        XCTAssertEqual(switched.deliveryMode, first.deliveryMode)
        let active = await manager.activeSession()
        XCTAssertEqual(active?.target, .window(id: 20))

        do {
            _ = try await manager.switchTarget(first.id, clientID: "dsh", target: .window(id: 30))
            XCTFail("another client must not move an existing lease")
        } catch let error as SessionError {
            XCTAssertEqual(error, .notFound)
        }
        try await manager.closeSession(first.id, clientID: "hermes")
        do {
            _ = try await manager.switchTarget(first.id, clientID: "hermes", target: .window(id: 40))
            XCTFail("a closed session cannot be retargeted")
        } catch let error as SessionError {
            XCTAssertEqual(error, .notFound)
        }
    }
    func testLeaseNonceIsPerSessionAndSurvivesTargetSwitch() async throws {
        let manager = SessionManager()
        let first = try await manager.openSession(
            clientID: "hermes", clientName: "Hermes", scope: .control,
            title: "First", target: .window(id: 1)
        )
        let switched = try await manager.switchTarget(first.id, clientID: "hermes", target: .window(id: 2))
        XCTAssertEqual(switched.leaseNonce, first.leaseNonce)
        try await manager.closeSession(first.id, clientID: "hermes")
        let second = try await manager.openSession(
            clientID: "hermes", clientName: "Hermes", scope: .control,
            title: "Second", target: .window(id: 1)
        )
        XCTAssertNotEqual(second.leaseNonce, first.leaseNonce)
    }

}
