import Foundation

/// Which AX attributes to set on an app so Chromium builds its accessibility tree.
///
/// Chromium skips building the tree until an assistive technology asks for it.
/// Electron apps respond to `AXManualAccessibility`, and any other app rejects
/// it, so it is safe to set on every app. Chromium browsers need
/// `AXEnhancedUserInterface`, which has a known cost: it breaks window
/// animations and window managers. That one is set only for the exact bundle
/// IDs below, never for an app that isn't on the list.
public enum AccessibilityWakeup {
    public static let manualAccessibility = "AXManualAccessibility"
    public static let enhancedUserInterface = "AXEnhancedUserInterface"

    /// Chromium browsers. Exact IDs, not prefixes. Only Chrome's ID has been
    /// checked against an installed bundle; the others are the published IDs.
    static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",   // Arc
        "org.chromium.Chromium",
    ]

    public static func attributes(forBundleID bundleID: String?) -> [String] {
        guard let bundleID, chromiumBrowsers.contains(bundleID) else { return [manualAccessibility] }
        return [manualAccessibility, enhancedUserInterface]
    }
}
