import Foundation

/// The text on either side of the cursor, cut out of a field's whole value.
public enum CursorContext {
    /// `location` and `length` are the selection as Accessibility reports it: UTF-16
    /// units, not characters. The selection itself is on neither side, because
    /// inserting replaces it. Each side is at most `window` characters, nil when empty.
    public static func split(_ text: String, location: Int, length: Int, window: Int)
        -> (preceding: String?, following: String?) {
        let count = text.utf16.count
        let start = max(0, min(location, count))
        let end = start + max(0, min(length, count - start))
        let preceding = String(text[..<String.Index(utf16Offset: start, in: text)].suffix(window))
        let following = String(text[String.Index(utf16Offset: end, in: text)...].prefix(window))
        return (preceding.isEmpty ? nil : preceding, following.isEmpty ? nil : following)
    }
}
