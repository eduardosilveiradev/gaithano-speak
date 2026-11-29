import Foundation

/// Which physical modifier keys are currently down.
///
/// Sides are tracked separately because the chord is defined by side: left Control +
/// left Option dictates, and the same keys on the right side do nothing, so the right
/// pair stays free for every other ⌃⌥ shortcut. `CGEventFlags.maskControl` and
/// `.maskAlternate` are set by either side and so cannot tell the two apart; the
/// caller derives these bits from the device-dependent flags instead
/// (`NX_DEVICEL*`/`NX_DEVICER*`), which is the only place the left/right distinction
/// actually exists in an event.
public struct HeldModifiers: OptionSet, Sendable, Equatable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let leftControl  = HeldModifiers(rawValue: 1 << 0)
    public static let rightControl = HeldModifiers(rawValue: 1 << 1)
    public static let leftOption   = HeldModifiers(rawValue: 1 << 2)
    public static let rightOption  = HeldModifiers(rawValue: 1 << 3)
}

/// The press-and-hold gesture. There is exactly one: where an utterance goes is
/// decided after it is spoken (a lasso makes it a question, the model may hand it to
/// an agent), never by which keys started it.
public enum HotkeyChord: String, Sendable, Equatable, CaseIterable {
    /// Left Control + Left Option.
    case dictation

    /// The keys that must be down for this chord to be engaged.
    public var required: HeldModifiers {
        switch self {
        case .dictation: return [.leftControl, .leftOption]
        }
    }
}

/// Turns a set of held modifiers into the chord that is engaged, if any.
public enum ChordResolver {

    /// Which chord `held` engages, given the one that was already engaged.
    ///
    /// **Superset, not equality.** Once the chord is down, an extra modifier joining it
    /// (a Shift the user is holding for something else, or the right-side Control)
    /// must not silently end the recording mid-sentence. `active` is kept in the
    /// signature so a held chord is recognised as the same one rather than re-pressed.
    public static func resolve(held: HeldModifiers, active: HotkeyChord?) -> HotkeyChord? {
        if let active, held.isSuperset(of: active.required) { return active }
        for chord in HotkeyChord.allCases where held.isSuperset(of: chord.required) {
            return chord
        }
        return nil
    }
}
