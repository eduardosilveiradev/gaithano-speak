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
        try await insert(text, onlyIf: { true })
    }

    /// `stillRight` is asked once the clipboard is ours and nothing else can run before
    /// the paste. Asked any earlier, the user could change apps during the wait.
    func insert(_ text: String, onlyIf stillRight: () -> Bool) async throws {
        try await ClipboardLoan.exclusively {
            guard stillRight() else { throw InsertionError.targetChanged }
            try await paste(text)
        }
    }

    private func paste(_ text: String) async throws {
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

/// One borrower of the clipboard at a time. A second one starting before the first has
/// put things back would save the first one's text as the user's, and restore that.
@MainActor
enum ClipboardLoan {
    private static var taken = false

    static func exclusively<T>(_ body: () async throws -> T) async rethrows -> T {
        while taken { await pause() }
        taken = true
        defer { taken = false }
        return try await body()
    }

    /// 20 ms, whether or not the surrounding task was cancelled.
    static func pause() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { continuation.resume() }
        }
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
