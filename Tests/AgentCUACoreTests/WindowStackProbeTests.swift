import CoreGraphics
import Testing
@testable import AgentCUACore

/// The pointer path decides reachability from the WindowServer window stack.
/// These cases pin the behaviour that replaced the accessibility hit test:
/// cheap, and never blocked by this app's own floating preview.
@Suite("WindowStackProbe")
struct WindowStackProbeTests {
    private func entry(_ id: UInt32, pid: pid_t, y: Double = 0, height: Double = 400,
                       width: Double = 600, layer: Int = 0, alpha: Double = 1) -> WindowStackEntry {
        WindowStackEntry(windowID: id, ownerPID: pid, ownerName: "app-\(pid)", layer: layer,
                         alpha: alpha, bounds: CGRect(x: 0, y: y, width: width, height: height))
    }

    @Test("Target on top is reachable")
    func targetOnTop() {
        let stack = [entry(10, pid: 500), entry(11, pid: 900)]
        #expect(WindowStackProbe.reachability(at: CGPoint(x: 50, y: 50), targetWindowID: 10,
                                              targetPID: 500, ignoringPIDs: [],
                                              entries: stack) == .reachable)
    }

    @Test("A foreign window above the target blocks the point")
    func foreignWindowBlocks() {
        let stack = [entry(20, pid: 900), entry(10, pid: 500)]
        let result = WindowStackProbe.reachability(at: CGPoint(x: 50, y: 50), targetWindowID: 10,
                                                   targetPID: 500, ignoringPIDs: [],
                                                   entries: stack)
        #expect(result == .covered(app: "app-900", windowID: 20))
    }

    @Test("This app's own floating preview is not an obstruction")
    func ownOverlayIsIgnored() {
        let stack = [entry(30, pid: 777), entry(10, pid: 500)]
        #expect(WindowStackProbe.reachability(at: CGPoint(x: 50, y: 50), targetWindowID: 10,
                                              targetPID: 500, ignoringPIDs: [777],
                                              entries: stack) == .reachable)
    }

    @Test("A sibling window of the target application blocks the point")
    func siblingWindowBlocks() {
        let stack = [entry(11, pid: 500), entry(10, pid: 500)]
        let result = WindowStackProbe.reachability(at: CGPoint(x: 50, y: 50), targetWindowID: 10,
                                                   targetPID: 500, ignoringPIDs: [],
                                                   entries: stack)
        #expect(result == .coveredBySibling(windowID: 11))
    }

    @Test("A point outside every window is not reachable")
    func outsideEveryWindow() {
        let stack = [entry(10, pid: 500, y: 600)]
        #expect(WindowStackProbe.reachability(at: CGPoint(x: 50, y: 50), targetWindowID: 10,
                                              targetPID: 500, ignoringPIDs: [],
                                              entries: stack) == .outsideTarget)
    }

    @Test("Desktop-picture layers and transparent windows do not count")
    func nonInteractiveLayersAreSkipped() {
        let stack = [entry(40, pid: 900, layer: 3), entry(41, pid: 901, alpha: 0),
                     entry(10, pid: 500)]
        #expect(WindowStackProbe.reachability(at: CGPoint(x: 50, y: 50), targetWindowID: 10,
                                              targetPID: 500, ignoringPIDs: [],
                                              entries: stack) == .reachable)
    }
}
