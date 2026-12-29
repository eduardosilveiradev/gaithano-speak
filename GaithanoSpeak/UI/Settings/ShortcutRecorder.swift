import SwiftUI
import AppKit
import SpeakCore

/// A button that shows a shortcut and, once clicked, takes the next one pressed.
struct ShortcutRecorder: View {
    @Bindable var environment: AppEnvironment
    let shortcut: KeyShortcut
    /// Who else has this shortcut, so two things never answer to the same keys.
    let action: ShortcutAction
    let onChange: (KeyShortcut) -> Void

    @State private var monitor: Any?
    @State private var problem: String?

    /// Stops whichever recorder is listening, so clicking a second one doesn't leave two.
    private static var stopCurrent: (() -> Void)?

    private var recording: Bool { monitor != nil }

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button(action: toggle) {
                    Text(label).frame(minWidth: 96)
                }
                .accessibilityLabel(recording ? "Press your new shortcut or Escape to cancel"
                                    : shortcut.isSet ? "Shortcut \(shortcut.displayName). Click to change"
                                    : "No shortcut. Click to record one")
                if shortcut.isSet && !recording {
                    Button { problem = nil; onChange(.none) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove shortcut")
                    .accessibilityLabel("Remove shortcut")
                }
            }
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear(perform: stop)
        // Closing the window or switching apps. Left listening, it would keep every
        // shortcut switched off.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private var label: String {
        if recording { return "Press Shortcut…" }
        return shortcut.isSet ? shortcut.displayName : "Set Shortcut"
    }

    private func toggle() {
        guard !recording else { stop(); return }
        problem = nil
        Self.stopCurrent?()
        Self.stopCurrent = stop
        // The event tap would otherwise act on the old shortcut before this sees it.
        environment.coordinator.pauseShortcuts(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            take(event)
            return nil
        }
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        Self.stopCurrent = nil
        environment.coordinator.pauseShortcuts(false)
    }

    private func take(_ event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: KeyShortcut.Modifiers = []
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if event.keyCode == 53 && modifiers.isEmpty { stop(); return }

        let new = KeyShortcut(keyCode: event.keyCode, modifiers: modifiers, key: Self.name(of: event))
        switch new.problem {
        case .needsModifier:
            problem = "Hold ⌘, ⌃ or ⌥ and press another key."
            return
        case .usesDictationKeys:
            problem = "⌃⌥ starts dictation. Choose another shortcut."
            return
        case nil: break
        }
        if let other = environment.settings.shortcuts.first(where: {
            $0.action != action && $0.shortcut.keyCode == new.keyCode && $0.shortcut.modifiers == new.modifiers
        }) {
            problem = "\(new.displayName) is already used for \(name(of: other.action))."
            return
        }
        problem = nil
        stop()
        onChange(new)
    }

    private func name(of action: ShortcutAction) -> String {
        switch action {
        case .rewrite: "the rewrite menu"
        case .pasteLast: "pasting the last dictation"
        case let .rewriteWith(id): "“\(environment.settings.rewriteStyles.first { $0.id == id }?.name ?? "a rewrite")”"
        }
    }

    private static func name(of event: NSEvent) -> String {
        let special: [UInt16: String] = [
            49: "Space", 36: "↩", 76: "⌤", 48: "⇥", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
            115: "↖", 119: "↘", 116: "⇞", 121: "⇟", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        return special[event.keyCode] ?? (event.characters(byApplyingModifiers: []) ?? "?").uppercased()
    }
}
