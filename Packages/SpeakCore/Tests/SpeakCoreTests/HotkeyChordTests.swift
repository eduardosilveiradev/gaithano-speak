import Testing
@testable import SpeakCore

@Suite("Hotkey chords")
struct HotkeyChordTests {

    @Test("Left Control + left Option dictates")
    func leftSideDictates() {
        #expect(ChordResolver.resolve(held: [.leftControl, .leftOption], active: nil) == .dictation)
    }

    @Test("A chord needs both of its keys")
    func partialChordsDoNotFire() {
        #expect(ChordResolver.resolve(held: [.leftControl], active: nil) == nil)
        #expect(ChordResolver.resolve(held: [.leftOption], active: nil) == nil)
        #expect(ChordResolver.resolve(held: [], active: nil) == nil)
    }

    /// The whole reason sides are tracked separately: with only the generic
    /// `.maskControl` / `.maskAlternate` flags this combination is indistinguishable
    /// from the real chord, and the right pair is left for other apps' shortcuts.
    @Test("The right-hand ⌃⌥ does nothing")
    func rightSideIsFree() {
        #expect(ChordResolver.resolve(held: [.rightControl, .rightOption], active: nil) == nil)
    }

    @Test("Mixed sides are not a chord")
    func mixedSidesAreNotAChord() {
        #expect(ChordResolver.resolve(held: [.leftControl, .rightOption], active: nil) == nil)
        #expect(ChordResolver.resolve(held: [.rightControl, .leftOption], active: nil) == nil)
    }

    @Test("An unrelated modifier joining a held chord doesn't end it")
    func extraModifiersDoNotBreakAHold() {
        let held: HeldModifiers = [.leftControl, .leftOption, .rightControl]
        #expect(ChordResolver.resolve(held: held, active: .dictation) == .dictation)
    }

    @Test("Releasing part of the chord ends it")
    func releaseEndsTheChord() {
        #expect(ChordResolver.resolve(held: [.leftOption], active: .dictation) == nil)
        #expect(ChordResolver.resolve(held: [], active: .dictation) == nil)
    }
}
