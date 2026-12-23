import Foundation
import Testing
@testable import AgentCUACore

/// A display-scoped observation sees every visible application, so the element
/// budget decides whose controls are reported at all. These tests pin the rule
/// that keeps a background application from disappearing: the frontmost app gets
/// the largest share, but never the entire tree, and every other app keeps a
/// minimum so its controls are present and labelled.
@Suite("Accessibility element budget")
struct AccessibilityBudgetTests {
    @Test("A single application receives the whole budget")
    func singleApplication() {
        #expect(AccessibilityReader.frontmostBudget(limit: 160, appCount: 1) == 160)
        #expect(AccessibilityReader.otherAppBudget(limit: 160, appCount: 1) == 160)
    }

    @Test("The frontmost application keeps the largest single share")
    func frontmostKeepsMajority() {
        let front = AccessibilityReader.frontmostBudget(limit: 160, appCount: 8)
        let other = AccessibilityReader.otherAppBudget(limit: 160, appCount: 8)
        #expect(front > other)
        #expect(front >= 24)
    }

    @Test("Every background application is guaranteed a minimum")
    func backgroundAppsKeepAMinimum() {
        #expect(AccessibilityReader.otherAppBudget(limit: 60, appCount: 20) >= 6)
        #expect(AccessibilityReader.otherAppBudget(limit: 1, appCount: 5) >= 6)
    }

    @Test("Budgets never exceed the total limit for a small app count")
    func budgetsFitTheLimit() {
        for appCount in 1...12 {
            let front = AccessibilityReader.frontmostBudget(limit: 160, appCount: appCount)
            let other = AccessibilityReader.otherAppBudget(limit: 160, appCount: appCount)
            #expect(front <= 160)
            #expect(other <= 160)
        }
    }

    @Test("Elements keep the application that produced them")
    func nodeCarriesApplication() {
        let node = AccessibilityNode(elementRef: "s.0", role: "AXButton", label: "Send",
                                     bounds: ScreenRect(x: 0, y: 0, width: 10, height: 10),
                                     enabled: true, appName: "Gemini", windowTitle: "Gemini",
                                     isFrontmostApp: false)
        #expect(node.appName == "Gemini")
        #expect(node.windowTitle == "Gemini")
        #expect(node.isFrontmostApp == false)
    }
}
