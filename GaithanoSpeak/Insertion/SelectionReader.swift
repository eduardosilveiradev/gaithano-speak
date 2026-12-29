import AppKit
import SpeakCore

/// Finds out what text is selected in the app in front.
@MainActor
enum SelectionReader {
    /// The selection, or nil if there is none.
    ///
    /// Accessibility first: it is instant and touches nothing. Many apps don't answer it
    /// (web pages, apps whose tree hasn't been built yet), so the fallback presses ⌘C
    /// and puts the clipboard back afterwards.
    static func read() async -> String? {
        AccessibilityContext.prepareFrontmostApp()
        if let text = AccessibilityContext.rawSelectedText() { return text }
        return await copySelection()
    }

    /// Whether `original` is still selected, in something that can be edited. Anything
    /// less certain counts as no: pasting over the wrong text can't be explained to the
    /// person whose text it was.
    static func canReplace(_ original: String) -> Bool {
        guard let current = AccessibilityContext.rawSelectedText() else { return false }
        return RewritePrompt.sameText(current, original) && AccessibilityContext.focusedElementIsEditable()
    }

    private static func copySelection() async -> String? {
        guard PermissionsService.accessibilityGranted else { return nil }
        await CommandKey.waitForRelease()
        guard !Task.isCancelled else { return nil }

        let pasteboard = NSPasteboard.general
        let saved = PasteboardSnapshot(pasteboard)
        let before = pasteboard.changeCount
        do { try CommandKey.post(CommandKey.c) } catch { return nil }

        // Not cancellable from here on: leaving early would leave the user's clipboard
        // holding the selection.
        for _ in 0..<25 where pasteboard.changeCount == before {
            await Self.pause()
        }
        guard pasteboard.changeCount != before else { return nil }
        let copied = pasteboard.changeCount
        let text = pasteboard.string(forType: .string)
        let wholeLine = pasteboard.data(forType: .init("org.chromium.web-custom-data"))
            .map(EditorClipboard.isCopyWithoutSelection) ?? false
        if pasteboard.changeCount == copied { saved.restore(to: pasteboard) }
        return wholeLine ? nil : text
    }

    /// 20 ms, whether or not the surrounding task was cancelled.
    private static func pause() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { continuation.resume() }
        }
    }
}
