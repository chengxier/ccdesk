import ApplicationServices
import Foundation
import Testing
@testable import AgentCUACore

@Suite("BackgroundAX")
struct BackgroundAXTests {
    func session(window: UInt32 = 1, generation: UInt64 = 1, lease: String = "a") -> AgentSession {
        AgentSession(id: "local", clientID: "client", clientName: "Client", scope: .control, title: "Test",
                     target: .window(id: window), targetGeneration: generation, leaseNonce: lease)
    }

    @Test func uncertainAXDeliveryIsTerminalAndNeverReportedAsDefiniteFailure() {
        let press = ActionEventPhase.phaseForError(BackgroundAXError.unconfirmedPress(AXError.cannotComplete.rawValue))
        #expect(press == .unconfirmed)
        #expect(press.isTerminal)
        #expect(ActionEventPhase.phaseForError(BackgroundAXError.unconfirmedEdit) == .unconfirmed)
        #expect(ActionEventPhase.phaseForError(BackgroundAXError.wrongWindow) == .failed)
    }

    @Test func staleRefCannotFallBackToFocusedField() async throws {
        let ax = AccessibilityReader()
        let target = session()
        await #expect(throws: AccessibilityReaderError.staleElement) {
            try await ax.backgroundType("a", elementRef: "expired.ref", session: target)
        }
        await #expect(throws: AccessibilityReaderError.staleElement) {
            try await ax.backgroundClick(at: ScreenPoint(x: 10, y: 5), elementRef: "expired.ref", session: target)
        }
    }

    @Test func refAndFocusValidateTargetGenerationAndLease() throws {
        let references = AccessibilityReader.References(target: .window(id: 1), generation: 1, elements: [:])
        #expect(references.matches(session()))
        #expect(!references.matches(session(window: 2)))
        #expect(!references.matches(session(generation: 3)))

        // A local proxy only. These tests never query or write a real UI.
        let element = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let focus = AXFieldFocus(element, session: session(), value: "A", selection: .init(anchor: 0, caret: 1))
        #expect(focus.matches(session()))
        #expect(!focus.matches(session(window: 2)))
        #expect(!focus.matches(session(generation: 3)))
        #expect(!focus.matches(session(lease: "b")))
        #expect(AXFieldFocus.fingerprint("é") != AXFieldFocus.fingerprint("e\u{0301}"))
    }

    @Test func protectedFieldsCannotBeRead() {
        #expect(!AccessibilityReader.canReadTextValue(role: "AXTextField", subrole: "AXSecureTextField"))
        #expect(!AccessibilityReader.canReadTextValue(role: "AXTextArea", subrole: "AXPasswordField"))
        #expect(!AccessibilityReader.canReadTextValue(role: "AXSecureTextField", subrole: ""))
        #expect(AccessibilityReader.canReadTextValue(role: "AXTextField", subrole: "AXSearchField"))
    }

    @Test func selectionAndWholeFieldReplacement() throws {
        let input = "旧👋🏼值"
        let selection = try AXVirtualSelection(value: input, range: CFRange(location: 1, length: 4))
        let edit = try selection.edit(input, inserting: "新🪐", replace: false)
        #expect(edit.value == "旧新🪐值")
        #expect(edit.selection == AXVirtualSelection(anchor: 4, caret: 4))
        #expect(try edit.selection.edit(edit.value, inserting: "!", replace: false).value == "旧新🪐!值")
        #expect(try selection.edit(input, inserting: "重写", replace: true).value == "重写")
        #expect(try selection.edit(input, inserting: "", replace: true).value == "")
    }

    @Test func cursorFallbackAndInvalidSelection() throws {
        let cursor = try AXVirtualSelection(value: "A😀B", range: nil)
        #expect(try cursor.edit("A😀B", inserting: "xy", replace: false).value == "A😀Bxy")
        for range in [CFRange(location: -1, length: 0), CFRange(location: 4, length: Int.max),
                      CFRange(location: 2, length: 0), CFRange(location: 0, length: -1)] {
            #expect(throws: BackgroundAXError.fieldUnavailable) {
                try AXVirtualSelection(value: "A😀B", range: range)
            }
        }
    }

    @Test func selectAllAndBackspaceAreLocalEdits() throws {
        let value = "Hi 👨‍👩‍👧‍👦!"
        let cursor = try AXVirtualSelection(value: value, range: nil)
        let all = try #require(try cursor.edit(value, chord: ActionPolicy.parse("cmd+a"), repeatCount: 1))
        #expect(all.value == value)
        #expect(all.replaced == nil)
        #expect(try all.selection.edit(value, inserting: "内容", replace: false).value == "内容")
        #expect(try cursor.edit(value, chord: ActionPolicy.parse("backspace"), repeatCount: 2)?.value == "Hi ")
        #expect(try all.selection.edit(value, chord: ActionPolicy.parse("delete"), repeatCount: 1)?.value == "")
    }

    @Test func shiftNavigationAndForwardDeleteRespectGraphemeBoundaries() throws {
        let value = "A🇨🇳B"
        let cursor = try AXVirtualSelection(value: value, range: nil)
        let left = try #require(try cursor.edit(value, chord: ActionPolicy.parse("shift+left"), repeatCount: 2))
        #expect(left.selection == AXVirtualSelection(anchor: 6, caret: 1))
        let right = try #require(try left.selection.edit(value, chord: ActionPolicy.parse("shift+right"), repeatCount: 1))
        #expect(try right.selection.edit(value, inserting: "C", replace: false).value == "A🇨🇳C")
        let home = try #require(try cursor.edit(value, chord: ActionPolicy.parse("cmd+left"), repeatCount: 1))
        #expect(try home.selection.edit(value, chord: ActionPolicy.parse("forwarddelete"), repeatCount: 2)?.value == "B")
        #expect(try home.selection.edit(value, chord: ActionPolicy.parse("backspace"), repeatCount: 3)?.value == value)
    }

    @Test func unrelatedKeyIsNeverTurnedIntoEdit() throws {
        let cursor = try AXVirtualSelection(value: "abc", range: nil)
        for key in ["cmd+x", "cmd+v", "a", "option+left", "cmd+delete", "return"] {
            #expect(try cursor.edit("abc", chord: ActionPolicy.parse(key), repeatCount: 1) == nil)
        }
    }

    @Test func groupedAttributesKeepColumnAlignmentAndGeometry() throws {
        var origin = CGPoint(x: -682.25, y: 420.5)
        var size = CGSize(width: 320.75, height: 26)
        var unsupported = AXError.attributeUnsupported
        let fields = try #require(AccessibilityReader.decodedAttributes(
            names: [kAXRoleAttribute, kAXHelpAttribute, kAXPositionAttribute, kAXDescriptionAttribute, kAXSizeAttribute],
            values: ["AXButton" as CFString, NSNull(), AXValueCreate(.cgPoint, &origin)!,
                     AXValueCreate(.axError, &unsupported)!, AXValueCreate(.cgSize, &size)!]))
        #expect(fields.count == 3)
        #expect(fields[kAXRoleAttribute] as? String == "AXButton")
        #expect(AccessibilityReader.bounds(from: fields) == CGRect(origin: origin, size: size))
    }

    @Test func groupedAttributesRejectInvalidGeometryAndTimeouts() throws {
        var origin = CGPoint(x: CGFloat.nan, y: 20)
        var size = CGSize(width: 52, height: 8)
        var lost = AXError.cannotComplete
        #expect(AccessibilityReader.bounds(from: [
            kAXPositionAttribute: AXValueCreate(.cgPoint, &origin)!,
            kAXSizeAttribute: AXValueCreate(.cgSize, &size)!,
        ]) == nil)
        #expect(AccessibilityReader.decodedAttributes(names: [kAXRoleAttribute], values: []) == nil)
        #expect(AccessibilityReader.decodedAttributes(names: [kAXRoleAttribute],
            values: [AXValueCreate(.axError, &lost)!]) == nil)
    }

    @Test func observeOnlyAndDisplayAreRejectedBeforeReadingTheDesktop() async throws {
        let ax = AccessibilityReader()
        let observer = AgentSession(clientID: "test", clientName: "test", scope: .observe,
                                    title: "Observer", target: .window(id: 7))
        let display = AgentSession(clientID: "test", clientName: "test", scope: .control,
                                   title: "Display", target: .display(id: "1"))
        await #expect(throws: SessionError.controlNotGranted) {
            try await ax.backgroundType("abc", session: observer)
        }
        await #expect(throws: BackgroundAXError.wrongWindow) {
            try await ax.backgroundClick(at: .init(x: 1, y: 1), session: display)
        }
    }
}

extension BackgroundAXTests {
    @Test func selectionScopesAmbiguousMatchesAndComposedCharacters() throws {
        let value = "一起 🧭 一起 👩🏽‍💻"
        #expect(throws: BackgroundAXError.selectionNotUnique) {
            try AXVirtualSelection.match(in: value, text: "一起")
        }
        #expect(throws: BackgroundAXError.selectionNotUnique) {
            try AXVirtualSelection.match(in: "aaa", text: "aa")
        }
        let selected = try AXVirtualSelection.match(in: value, text: "一起", prefix: "🧭 ", suffix: " 👩🏽‍💻")
        #expect(try selected.edit(value, inserting: "同行", replace: false).value == "一起 🧭 同行 👩🏽‍💻")
        let end = try AXVirtualSelection.match(in: value, text: "👩🏽‍💻", mode: .after)
        #expect(try end.edit(value, inserting: "!", replace: false).value == value + "!")
        let before = try AXVirtualSelection.match(in: value, text: "🧭", mode: .before)
        #expect(try before.edit(value, inserting: "!", replace: false).value == "一起 !🧭 一起 👩🏽‍💻")
    }
}
