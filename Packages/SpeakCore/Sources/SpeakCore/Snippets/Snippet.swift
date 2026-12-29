import Foundation

/// A phrase that stands for longer text: say "my address", get the address.
public struct Snippet: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var trigger: String
    public var text: String

    public init(id: UUID = UUID(), trigger: String, text: String) {
        self.id = id
        self.trigger = trigger
        self.text = text
    }
}

/// Finds snippet phrases in what was said and swaps in their text.
///
/// The swap happens after the formatter, so a model never sees the text (it may be an
/// address or a private link) and never gets to reword it.
public struct SnippetExpander: Sendable {
    private let snippets: [(snippet: Snippet, words: String)]

    public init(_ snippets: [Snippet] = []) {
        self.snippets = snippets
            .map { ($0, UtteranceGate.normalize($0.trigger)) }
            .filter { !$0.1.isEmpty && !$0.0.text.isEmpty }
            // Longest first, so "my work address" is not eaten by "work address".
            .sorted { $0.1.count > $1.1.count }
    }

    /// The text for an utterance that is nothing but a trigger, however it was
    /// punctuated.
    public func wholeUtterance(_ said: String) -> String? {
        let words = UtteranceGate.normalize(said)
        return snippets.first { $0.words == words }?.snippet.text
    }

    /// The triggers that occur in `said`, as the user wrote them.
    public func triggers(in said: String) -> [String] {
        matches(in: said).map(\.snippet.trigger)
    }

    /// Whether every trigger in `said` is still in `written`. A model that reworded one
    /// would otherwise lose the snippet without a sign.
    public func survived(from said: String, in written: String) -> Bool {
        let kept = triggers(in: written)
        return triggers(in: said).allSatisfy { wanted in
            kept.filter { $0 == wanted }.count >= triggers(in: said).filter { $0 == wanted }.count
        }
    }

    public func expand(_ text: String) -> String {
        var result = text
        for match in matches(in: text).reversed() {
            result.replaceSubrange(match.range, with: match.snippet.text)
        }
        return result
    }

    /// Every trigger in `text`, in order, never overlapping. All of them are found in the
    /// original text, so one snippet's text can't set off another.
    private func matches(in text: String) -> [(range: Range<String.Index>, snippet: Snippet)] {
        var found: [(range: Range<String.Index>, snippet: Snippet)] = []
        for (snippet, words) in snippets {
            let pattern = "(?<![\\p{L}\\p{N}])"
                + words.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
                    .joined(separator: "[\\s\\p{P}]{1,3}")
                + "(?![\\p{L}\\p{N}])"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text),
                      !found.contains(where: { $0.range.overlaps(range) }) else { continue }
                found.append((range, snippet))
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
