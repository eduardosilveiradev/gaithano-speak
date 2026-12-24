import Foundation

/// Non-AI transcript cleanup: the always-available fallback when the on-device
/// model is unavailable, refuses, or times out. Conservative by design — it only
/// does things that can't change meaning: strip a small set of filler words,
/// collapse whitespace, capitalize sentences, and fix spacing around punctuation.
public struct DeterministicCleanup: TextFormatter {
    public let id: FormatterID = .deterministic

    /// Filler words removed only when standing alone (never inside another word).
    static let fillers: Set<String> = ["um", "uh", "erm", "uhh", "umm", "hmm", "mhm"]

    public init() {}

    public func format(_ raw: String, hints: FormattingHints) async throws -> FormattedResult {
        FormattedResult(text: Self.clean(raw), formatter: .deterministic)
    }

    public static func clean(_ input: String) -> String {
        var text = input

        // Remove standalone filler words (case-insensitive, whole word). "uh-huh" is a
        // word of its own, not a filler with something after it.
        let filler = "(?<![\\p{L}\\p{N}])(?<![\\p{L}\\p{N}][-'’])"
            + "(?:" + fillers.sorted().map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|") + ")"
            + "(?![\\p{L}\\p{N}]|[-'’][\\p{L}\\p{N}])"
        let run = "\(filler)(?:[ \\t,]+\(filler))*"
        // The punctuation around a filler belongs to it, or it is left behind: ", hello".
        // Said as its own sentence, then at the end of a clause, then anywhere else.
        text = replaceRegex(text, "(?i)(^|[.!?…]\\s+|\\n)\(run)[ \\t]*[.!?…]+[ \\t]*", "$1")
        text = replaceRegex(text, "(?i)[ \\t,]*\(run)(?=[ \\t]*(?:[.!?;:…\\n]|$))", "")
        text = replaceRegex(text, "(?i)\(run)[ \\t]*,?", "")

        // Tighten spacing before punctuation: " ," -> ",". A dot with a word right after
        // it is the start of that word (".NET", ".5"), not the end of the last one.
        text = replaceRegex(text, #"\s+([,!?;:]|\.(?![\p{L}\p{N}]))"#, "$1")
        // Collapse runs of whitespace.
        text = replaceRegex(text, #"[ \t]{2,}"#, " ")
        // Trim spaces around newlines.
        text = replaceRegex(text, #"[ \t]*\n[ \t]*"#, "\n")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)

        text = capitalizeSentences(text)
        return text
    }

    /// Capitalize the first letter of the text and the first letter after a
    /// sentence terminator. A terminator only ends a sentence when a space follows it;
    /// otherwise "node.js" and "3.5" would each start a new one.
    static func capitalizeSentences(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var result = ""
        result.reserveCapacity(input.count)
        var capitalizeNext = true
        var terminated = false
        for char in input {
            if capitalizeNext, char.isLetter {
                result.append(contentsOf: String(char).uppercased())
            } else {
                result.append(char)
            }
            if char.isLetter || char.isNumber {
                capitalizeNext = false
                terminated = false
            } else if char == "." || char == "!" || char == "?" {
                terminated = true
            } else if char == "\n" || (terminated && char.isWhitespace) {
                capitalizeNext = true
            }
        }
        return result
    }

    private static func replaceRegex(_ text: String, _ pattern: String, _ template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
    }
}
