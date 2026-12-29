import AppKit

/// The "Rewrite with Gaithano Speak" item macOS adds to the right-click menu of selected
/// text. Declared under `NSServices` in Info.plist; `rewriteSelection` is its NSMessage.
///
/// It only takes text and never declares that it returns any. A service that returns text
/// holds the other app frozen until it answers, which a model takes seconds to do, and
/// macOS offers it only where the text can be edited.
@MainActor
final class RewriteService: NSObject {
    private let onText: (String) -> Void
    /// The last app in front that wasn't this one: where the text was right-clicked.
    private var source: NSRunningApplication?
    private var observer: (any NSObjectProtocol)?

    init(onText: @escaping (String) -> Void) {
        self.onText = onText
    }

    func register() {
        note(NSWorkspace.shared.frontmostApplication)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.note(NSWorkspace.shared.frontmostApplication) }
        }
        NSApp.servicesProvider = self
        // macOS otherwise notices a newly installed app's services at the next login.
        NSUpdateDynamicServices()
    }

    @objc func rewriteSelection(_ pasteboard: NSPasteboard, userData: String?,
                                error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = pasteboard.string(forType: .string) else {
            error.pointee = "No text was selected."
            return
        }
        // Returning lets macOS finish with the service before focus moves again.
        Task {
            await returnFocus()
            onText(text)
        }
    }

    private func note(_ app: NSRunningApplication?) {
        if let app, app != .current { source = app }
    }

    /// macOS brings an app to the front to run its service, which takes the keyboard away
    /// from the selection that is about to be replaced. Give it back, and wait until it
    /// has stayed there: the activation can land after this is called.
    private func returnFocus() async {
        guard let source, !source.isTerminated else { return }
        var settled = 0
        for _ in 0..<20 where settled < 3 {
            if NSWorkspace.shared.frontmostApplication == source {
                settled += 1
            } else {
                settled = 0
                NSApp.yieldActivation(to: source)
                source.activate()
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
