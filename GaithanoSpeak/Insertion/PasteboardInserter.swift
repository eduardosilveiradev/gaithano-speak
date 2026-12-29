import AppKit
import CoreGraphics
import SpeakCore

/// Inserts text by placing it on the pasteboard and synthesizing ⌘V, then
/// restoring the previous clipboard contents. The most universally reliable
/// method (works in Electron, terminals, web apps). Requires Accessibility.
@MainActor
struct PasteboardInserter: TextInserter {
    /// Pasteboard type well-behaved clipboard managers skip.
    private static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    func insert(_ text: String) async throws {
        let pasteboard = NSPasteboard.general

        let saved = PasteboardSnapshot(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: Self.transientType)
        let writeCount = pasteboard.changeCount

        try synthesizePaste()

        // Restore only if nothing else grabbed the clipboard after us.
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard pasteboard.changeCount == writeCount else {
            Log.insert.info("Clipboard changed after paste; leaving new contents.")
            return
        }
        saved.restore(to: pasteboard)
    }

    private func synthesizePaste() throws {
        try CommandKey.post(CommandKey.v)
    }
}

/// Everything on the clipboard, so it can be put back after borrowing it.
@MainActor
struct PasteboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ pasteboard: NSPasteboard) {
        items = pasteboard.pasteboardItems?.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { dict[type] = data }
            }
            return dict
        } ?? []
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        pasteboard.writeObjects(items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict { item.setData(data, forType: type) }
            return item
        })
    }
}

/// Presses ⌘ and a key in the app in front.
@MainActor
enum CommandKey {
    static let c: CGKeyCode = 8
    static let v: CGKeyCode = 9

    static func post(_ key: CGKeyCode) throws {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            throw InsertionError.noEventSource
        }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
            throw InsertionError.eventCreationFailed
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    /// Wait for the user to let go of the shortcut that asked for this. An app that reads
    /// the keyboard's real state would otherwise see ⌃⌘C where ⌘C was sent.
    static func waitForRelease() async {
        let held: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        for _ in 0..<50 where !CGEventSource.flagsState(.hidSystemState).isDisjoint(with: held) {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
