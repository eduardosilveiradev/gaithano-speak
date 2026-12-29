import Foundation

/// "Okay, stop", said to end a hands-free recording.
public enum StopPhrase {
    /// Only at the very end: "okay, stop doing that" carries on.
    private static let pattern = #"(?<![\p{L}\p{N}])(?:ok|okay|o\.k\.)[\s\p{P}]+stop[\s\p{P}]*$"#

    public static func ends(_ transcript: String) -> Bool {
        range(in: transcript) != nil
    }

    /// The transcript without the phrase, and without the comma that led up to it.
    public static func removed(from transcript: String) -> String {
        guard let range = range(in: transcript) else { return transcript }
        var kept = String(transcript[..<range.lowerBound])
        while let last = kept.last, last.isWhitespace || ",;:-–—".contains(last) { kept.removeLast() }
        return kept
    }

    private static func range(in transcript: String) -> Range<String.Index>? {
        transcript.range(of: pattern, options: [.regularExpression, .caseInsensitive])
    }
}

/// Notices when someone who was talking has just paused, which is the moment to find out
/// whether the last thing they said was the stop phrase. Checking only there costs one
/// short transcription per pause instead of one per second, and never catches "okay,
/// stop" halfway through "okay, stop doing that".
public struct PauseDetector: Sendable {
    /// How much of the recording to look at, and to transcribe.
    public static let window: TimeInterval = 4
    static let pause: TimeInterval = 0.6
    static let minimumSpeech: TimeInterval = 0.2
    /// Below this nothing counts as speech, however quiet the room (`VoiceActivity`'s
    /// threshold). Above it, silence is judged against the speaker's own level, so a fan
    /// doesn't read as someone who never stops talking.
    static let floor: Float = 0.006
    static let relative: Float = 0.12

    private var reported = false

    public init() {}

    /// Whether `tail`, the newest samples of the recording, ends in a pause that hasn't
    /// been reported yet.
    public mutating func justPaused(_ tail: [Float], sampleRate: Int = 16_000) -> Bool {
        let size = sampleRate / 50
        let levels = stride(from: 0, to: tail.count - size + 1, by: size).map { start -> Float in
            var sum: Float = 0
            for i in start..<(start + size) { sum += tail[i] * tail[i] }
            return (sum / Float(size)).squareRoot()
        }
        let threshold = max(Self.floor, (levels.max() ?? 0) * Self.relative)
        let quiet = levels.reversed().prefix { $0 < threshold }.count
        guard Double(quiet) / 50 >= Self.pause else {
            reported = false
            return false
        }
        let voiced = levels.filter { $0 >= threshold }.count
        guard !reported, Double(voiced) / 50 >= Self.minimumSpeech else { return false }
        reported = true
        return true
    }
}
