import Testing
import Foundation
@testable import SpeakCore

@Suite("Stop phrase")
struct StopPhraseTests {
    @Test("Ends a recording however it is punctuated, and isn't typed", arguments: [
        ("Send it by Friday. Okay, stop.", "Send it by Friday."),
        ("Send it by Friday, ok stop", "Send it by Friday"),
        ("Send it by Friday okay. Stop!", "Send it by Friday"),
        ("OKAY STOP", ""),
    ])
    func ends(said: String, kept: String) {
        #expect(StopPhrase.ends(said))
        #expect(StopPhrase.removed(from: said) == kept)
    }

    @Test("Anything after it, or only half of it, is dictation", arguments: [
        "Okay, stop doing that", "Please stop.", "Okay.", "The bus will stop", "Lookay stop", "Okay, stops",
    ])
    func carriesOn(_ said: String) {
        #expect(!StopPhrase.ends(said))
        #expect(StopPhrase.removed(from: said) == said)
    }

    private func sound(_ level: Float, _ seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { level * sin(Float($0) * 0.2) }
    }

    @Test("A pause after speech is reported once, and again after more speech")
    func pause() {
        let talk = sound(0.2, 1)
        #expect(reports([
            talk, talk + sound(0, 0.4), talk + sound(0, 0.7), talk + sound(0, 0.9),
            talk + sound(0, 0.9) + sound(0.2, 0.5), sound(0.2, 0.5) + sound(0, 0.7),
        ]) == [false, false, true, false, false, true])
    }

    /// What one detector says about each of these in turn.
    private func reports(_ tails: [[Float]]) -> [Bool] {
        var detector = PauseDetector()
        return tails.map { detector.justPaused($0) }
    }

    @Test("Works over background noise, and not on silence or noise alone")
    func noise() {
        #expect(reports([sound(0.2, 1) + sound(0.015, 0.7)]) == [true])
        #expect(reports([sound(0.015, 4), sound(0, 4), []]) == [false, false, false])
    }
}
