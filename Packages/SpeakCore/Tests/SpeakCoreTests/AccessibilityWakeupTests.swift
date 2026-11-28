import Testing
@testable import SpeakCore

@Suite("Accessibility wakeup")
struct AccessibilityWakeupTests {
    @Test("Enhanced UI is set only on listed Chromium browsers")
    func attributesPerApp() {
        let both = [AccessibilityWakeup.manualAccessibility, AccessibilityWakeup.enhancedUserInterface]
        let manual = [AccessibilityWakeup.manualAccessibility]
        #expect(AccessibilityWakeup.attributes(forBundleID: "com.google.Chrome") == both)
        #expect(AccessibilityWakeup.attributes(forBundleID: "company.thebrowser.Browser") == both)
        #expect(AccessibilityWakeup.attributes(forBundleID: "com.tinyspeck.slackmacgap") == manual)
        #expect(AccessibilityWakeup.attributes(forBundleID: "com.apple.Safari") == manual)
        #expect(AccessibilityWakeup.attributes(forBundleID: "com.google.Chrome.helper") == manual)
        #expect(AccessibilityWakeup.attributes(forBundleID: nil) == manual)
    }
}
