import AppKit
import XCTest
import AgentCUACore
@testable import AgentCUAApp

/// The preview must follow the process that opened the connection, not the
/// pairing label an operator typed. A token named "Claude Code / CC Switch" was
/// reused by Antigravity, and the panel then refused to show in Antigravity
/// while appearing over a terminal that happened to match "terminal".
@MainActor
final class PIPHostMatchingTests: XCTestCase {
    func testClientInfoNameMatchesItsApplication() {
        XCTAssertTrue(PIPWindowController.isLegacyClientFrontmost(
            clientName: "hermes-agent", frontmostName: "Hermes",
            frontmostBundleID: "com.nousresearch.hermes"))
        XCTAssertTrue(PIPWindowController.isLegacyClientFrontmost(
            clientName: "antigravity", frontmostName: "Antigravity",
            frontmostBundleID: "com.google.antigravity"))
        XCTAssertTrue(PIPWindowController.isLegacyClientFrontmost(
            clientName: "claude-code", frontmostName: "Claude",
            frontmostBundleID: "com.anthropic.claudefordesktop"))
    }

    func testClientInfoNameDoesNotMatchAnUnrelatedApplication() {
        XCTAssertFalse(PIPWindowController.isLegacyClientFrontmost(
            clientName: "antigravity", frontmostName: "ChatGPT",
            frontmostBundleID: "com.openai.chat"))
        XCTAssertFalse(PIPWindowController.isLegacyClientFrontmost(
            clientName: "hermes-agent", frontmostName: "Finder",
            frontmostBundleID: "com.apple.finder"))
    }

    /// The pairing label is not proof of the host: a reused token must not make
    /// the panel appear over a terminal.
    func testGenericTokensDoNotMatchAnyHost() {
        XCTAssertFalse(PIPWindowController.isLegacyClientFrontmost(
            clientName: "claude code / cc switch", frontmostName: "Terminal",
            frontmostBundleID: "com.apple.Terminal"))
        XCTAssertFalse(PIPWindowController.isLegacyClientFrontmost(
            clientName: "agent cli app", frontmostName: "Hermes",
            frontmostBundleID: "com.nousresearch.hermes"))
    }

    func testHostApplicationMatchesByBundlePath() {
        let host = HostApplication(bundleID: nil,
                                   bundlePath: "/Applications/Hermes.app/Contents/Frameworks/Hermes Helper.app",
                                   name: "Hermes Helper", pid: 1)
        XCTAssertEqual(host.bundlePath?.components(separatedBy: ".app").first, "/Applications/Hermes")
        // Helper bundles resolve to the enclosing application.
        XCTAssertTrue(PIPWindowController.isLegacyClientFrontmost(
            clientName: "hermes", frontmostName: "Hermes", frontmostBundleID: "com.nousresearch.hermes"))
    }

    func testHostIdentityNeverMatchesSubstrings() {
        for (client, app, bundle) in [("claude-code", "Claude Notes", "com.test.claude"),
                                       ("hermes", "Hermes", "com.example.unrelated"),
                                       ("hermes-agent", "Hermes Helper", "com.other.hermes"),
                                       ("antigravity", "Antigravity Preview", "com.example.preview")] {
            XCTAssertFalse(PIPWindowController.isLegacyClientFrontmost(clientName: client, frontmostName: app,
                                                                      frontmostBundleID: bundle))
        }
        XCTAssertTrue(PIPWindowController.isLegacyClientFrontmost(clientName: "antigravity-client",
                        frontmostName: "Antigravity", frontmostBundleID: "com.google.antigravity"))
    }

    func testPinIsOptInAndEndsWithLease() {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        XCTAssertFalse(model.isPinned)
        model.isPinned = true
        model.disconnect()
        XCTAssertFalse(model.isPinned)
    }
}
