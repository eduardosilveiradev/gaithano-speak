import Foundation

/// A keyboard shortcut the user picked: one key plus modifiers.
public struct KeyShortcut: Codable, Equatable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    /// Virtual key code: a position on the keyboard, which is what the event tap sees.
    public var keyCode: UInt16
    public var modifiers: Modifiers
    /// What is printed on that key in the user's layout, recorded when they pressed it.
    public var key: String

    public init(keyCode: UInt16, modifiers: Modifiers, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// Switched off. A value rather than an optional: a nil is left out of the saved
    /// JSON, and a missing key decodes to the default, so "off" would turn itself on.
    public static let none = KeyShortcut(keyCode: .max, modifiers: [], key: "")
    public var isSet: Bool { self != .none }

    public static let rewriteDefault = KeyShortcut(keyCode: 15, modifiers: [.control, .command], key: "R")
    public static let pasteLastDefault = KeyShortcut(keyCode: 9, modifiers: [.control, .command], key: "V")

    /// Each key as macOS draws it, in the order macOS lists them.
    public var symbols: [String] {
        guard isSet else { return [] }
        var out: [String] = []
        if modifiers.contains(.control) { out.append("⌃") }
        if modifiers.contains(.option) { out.append("⌥") }
        if modifiers.contains(.shift) { out.append("⇧") }
        if modifiers.contains(.command) { out.append("⌘") }
        return out + [key]
    }

    public var displayName: String { symbols.joined() }

    public enum Problem: Equatable, Sendable {
        /// A bare key, or Shift plus a key, is something people type.
        case needsModifier
        /// Left ⌃⌥ starts dictation the instant it is down, so nothing built on it can
        /// ever be pressed without also starting to listen.
        case usesDictationKeys
    }

    /// Why this can't be a system-wide shortcut, or nil if it can.
    public var problem: Problem? {
        if modifiers.isDisjoint(with: [.control, .option, .command]) { return .needsModifier }
        if modifiers.isSuperset(of: [.control, .option]) { return .usesDictationKeys }
        return nil
    }
}

/// What a system-wide shortcut does.
public enum ShortcutAction: Equatable, Hashable, Sendable {
    /// Open the rewrite menu for the selected text.
    case rewrite
    /// Rewrite the selected text one way, with no menu.
    case rewriteWith(styleID: String)
    /// Type the last dictation again.
    case pasteLast
}
