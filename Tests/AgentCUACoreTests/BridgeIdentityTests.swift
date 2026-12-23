import XCTest
@testable import AgentCUACore

final class BridgeIdentityTests: XCTestCase {
    func testRuntimeInsideXcodeIsNotAnXcodeClient() {
        XCTAssertTrue(PeerProcess.isInterpreter("/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python"))
        XCTAssertFalse(PeerProcess.isInterpreter("/Applications/Xcode.app/Contents/MacOS/Xcode"))
    }

    func testHandshakeResolvesLogicalHostIndependentlyOfBridge() {
        let peer = HostApplication(bundleID: "com.apple.dt.Xcode", bundlePath: "/Applications/Xcode.app", name: "Xcode", pid: 7)
        let host = HostApplication.resolve(peer: peer, clientName: "antigravity-client")
        XCTAssertEqual(host?.name, "Antigravity")
        XCTAssertNil(host?.bundleID)
        XCTAssertEqual(HostApplication.resolve(peer: peer, clientName: nil), peer)
    }

    func testCLIUsesRealTerminalPeer() {
        let terminal = HostApplication(bundleID: "com.apple.Terminal", bundlePath: nil, name: "Terminal", pid: 42)
        XCTAssertEqual(HostApplication.resolve(peer: terminal, clientName: "claude-code"), terminal)
        XCTAssertEqual(HostApplication.resolve(peer: terminal, clientName: "hermes-agent"), terminal)
        XCTAssertNotEqual(HostApplication.resolve(peer: terminal, clientName: "antigravity-client"), terminal)
    }
}
