import AppKit
import ApplicationServices
import SpeakCore

/// Best-effort reader of the focused text field's contents around the cursor, via
/// the Accessibility API. Used to merge new dictation into existing text cleanly.
/// Returns nils whenever the focused app doesn't expose an AX text value (some still
/// don't, even with `prepareFrontmostApp()`) — the pipeline degrades gracefully.
@MainActor
enum AccessibilityContext {
    struct Context {
        var precedingText: String?
        var followingText: String?
    }

    /// The focused element of the frontmost app. Asked of the app, not the system-wide
    /// element: an Electron app answers the system-wide query with
    /// `kAXErrorCannotComplete` even after `prepareFrontmostApp()`, and answers this one.
    /// A short timeout, because a hung app would otherwise hold the main actor.
    private static func focusedElement() -> AXUIElement? {
        var focused: CFTypeRef?
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
               let element = focused { return (element as! AXUIElement) }
        }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return nil }
        return (element as! AXUIElement)
    }

    /// How much text on each side of the cursor to hand the model.
    private static let window = 240

    /// Pids already asked to build their AX tree, and when. Chromium keeps the tree
    /// for the life of the process, so asking once per launch is enough.
    /// ponytail: keyed by pid, so a recycled pid is skipped; key by launch date if that ever matters.
    private static var prepared: [pid_t: ContinuousClock.Instant] = [:]

    /// Ask the frontmost app to build its accessibility tree, so the reads at format
    /// time find a value. Electron apps honour `AXManualAccessibility`; every other
    /// app rejects it and the error is ignored. Chromium browsers also get
    /// `AXEnhancedUserInterface`, and only the browsers `AccessibilityWakeup` lists,
    /// because that attribute breaks window animations and window managers.
    static func prepareFrontmostApp() {
        guard PermissionsService.accessibilityGranted,
              let app = NSWorkspace.shared.frontmostApplication,
              prepared[app.processIdentifier] == nil else { return }
        let started = ContinuousClock.now
        prepared[app.processIdentifier] = started

        let element = AXUIElementCreateApplication(app.processIdentifier)
        // This runs on the main actor before the mic opens: a hung app must not
        // stall recording for the 6s default messaging timeout.
        AXUIElementSetMessagingTimeout(element, 0.25)
        for attribute in AccessibilityWakeup.attributes(forBundleID: app.bundleIdentifier) {
            _ = AXUIElementSetAttributeValue(element, attribute as CFString, kCFBooleanTrue)
        }
        let elapsed = started.duration(to: .now) / .milliseconds(1)
        Log.format.debug("ax prepare \(app.bundleIdentifier ?? "?", privacy: .public) ms=\(elapsed, format: .fixed(precision: 1), privacy: .public)")
    }

    /// "T3 Code, window "gaithano-speak"": the app and window that had focus. Nil
    /// without Accessibility. The window title is the user's own data and only ever
    /// goes into an agent's prompt, which is where it is needed.
    static func frontmostPlace() -> String? {
        guard PermissionsService.accessibilityGranted,
              let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let name = app.localizedName ?? app.bundleIdentifier ?? "an app"
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.25)
        var window: CFTypeRef?
        var title: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
           let window,
           AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
           let title = title as? String, !title.isEmpty {
            return "\(name), in the window titled \"\(title.prefix(120))\""
        }
        return name
    }

    static func focusedTextContext() -> Context {
        let started = ContinuousClock.now
        let context = readFocusedTextContext()
        #if DEBUG
        logReadability(elapsed: started.duration(to: .now) / .milliseconds(1))
        #endif
        return context
    }

    #if DEBUG
    /// Pids whose first read has been logged.
    private static var readOnce: Set<pid_t> = []

    /// Which reads work in the frontmost app, and how long the real read took.
    /// Booleans, lengths and milliseconds only, never the text: it's the user's writing.
    /// The probes run after the clock stops, and only in debug builds.
    private static func logReadability(elapsed: Double) {
        guard PermissionsService.accessibilityGranted,
              let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        let first = readOnce.insert(pid).inserted
        let sincePrepare = prepared[pid].map { $0.duration(to: .now) / .milliseconds(1) } ?? -1

        var valueLength = -1
        var hasRange = false
        let element = focusedElement()
        if let element {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
               let text = value as? String {
                valueLength = text.count
            }
            var range: CFTypeRef?
            hasRange = AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &range) == .success
        }
        let hasCaret = caretScreenRect() != nil
        Log.format.debug("ax read \(app.bundleIdentifier ?? "?", privacy: .public) first=\(first, privacy: .public) ms=\(elapsed, format: .fixed(precision: 1), privacy: .public) sincePrepareMs=\(sincePrepare, format: .fixed(precision: 0), privacy: .public) focus=\(element != nil, privacy: .public) value=\(valueLength >= 0, privacy: .public) len=\(valueLength, privacy: .public) range=\(hasRange, privacy: .public) caret=\(hasCaret, privacy: .public)")
    }
    #endif

    private static func readFocusedTextContext() -> Context {
        guard PermissionsService.accessibilityGranted else { return Context() }

        guard let axElement = focusedElement() else { return Context() }

        // Full text value of the field.
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axElement, kAXValueAttribute as CFString, &valueRef) == .success,
              let text = valueRef as? String else {
            return Context()
        }

        // Cursor position (selected text range → location).
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axElement, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeValue = rangeRef else {
            // No cursor info — treat the whole field as preceding context.
            return Context(precedingText: String(text.suffix(window)), followingText: nil)
        }

        var cfRange = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &cfRange) else {
            return Context(precedingText: String(text.suffix(window)), followingText: nil)
        }

        let sides = CursorContext.split(text, location: cfRange.location, length: cfRange.length, window: window)
        return Context(precedingText: sides.preceding, followingText: sides.following)
    }

    /// Text the user currently has selected in the focused element, or nil if there
    /// is no selection or the app doesn't expose one. Talk uses this to ground a
    /// question like "what does this mean?" in whatever the user highlighted.
    static func selectedText() -> String? {
        guard let selected = rawSelectedText() else { return nil }
        let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether the focused element is one the user can type in. A page or a message in a
    /// chat log has a selection too, and pasting there does nothing.
    static func focusedElementIsEditable() -> Bool {
        guard PermissionsService.accessibilityGranted, let element = focusedElement() else { return false }
        return [kAXSelectedTextAttribute, kAXValueAttribute].contains { attribute in
            var settable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
                && settable.boolValue
        }
    }

    /// The selection exactly as it is, spaces and line breaks included.
    static func rawSelectedText() -> String? {
        guard PermissionsService.accessibilityGranted else { return nil }

        guard let element = focusedElement() else { return nil }

        var selectedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,
                                            kAXSelectedTextAttribute as CFString,
                                            &selectedRef) == .success,
              let selected = selectedRef as? String, !selected.isEmpty else {
            return nil
        }
        return selected
    }

    /// Screen bounds of the text insertion caret, in Core Graphics global coordinates
    /// (top-left origin), or nil if the focused element doesn't expose it. Native
    /// text views support this; most Electron/web apps (Claude Desktop, browsers, VS
    /// Code) return nothing, so callers must have a fallback.
    static func caretScreenRect() -> CGRect? {
        guard PermissionsService.accessibilityGranted else { return nil }

        guard let ax = focusedElement() else { return nil }

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeValue = rangeRef else { return nil }
        var cursor = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &cursor) else { return nil }

        // Zero-length range at the cursor → the caret's rect.
        var caretRange = CFRange(location: cursor.location, length: 0)
        guard let caretRangeValue = AXValueCreate(.cfRange, &caretRange) else { return nil }

        var boundsRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                ax, kAXBoundsForRangeParameterizedAttribute as CFString, caretRangeValue, &boundsRef) == .success,
              let boundsValue = boundsRef else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &rect) else { return nil }

        // A collapsed caret has zero width but a real height; reject empty rects.
        guard rect.height > 1, rect.width >= 0, rect.origin.x.isFinite, rect.origin.y.isFinite else { return nil }
        return rect
    }
}
