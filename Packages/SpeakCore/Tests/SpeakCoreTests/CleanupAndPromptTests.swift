import Testing
import Foundation
@testable import SpeakCore

@Suite("Deterministic cleanup")
struct DeterministicCleanupTests {

    @Test("Strips standalone filler words")
    func stripsFillers() {
        let out = DeterministicCleanup.clean("um so uh this is a test")
        #expect(!out.lowercased().contains("um "))
        #expect(out.contains("this is a test"))
    }

    @Test("Does not strip fillers inside words")
    func keepsFillersInWords() {
        let out = DeterministicCleanup.clean("the umbrella is huge")
        #expect(out.contains("umbrella"))
    }

    @Test("Capitalizes the first letter and after sentence terminators")
    func capitalizes() {
        #expect(DeterministicCleanup.clean("hello world") == "Hello world")
        #expect(DeterministicCleanup.clean("hi there. how are you") == "Hi there. How are you")
    }

    @Test("Tightens spacing before punctuation")
    func tightensPunctuation() {
        #expect(DeterministicCleanup.clean("wait , what ?") == "Wait, what?")
    }

    @Test("Collapses repeated whitespace and trims")
    func collapsesWhitespace() {
        #expect(DeterministicCleanup.clean("too    many     spaces  ") == "Too many spaces")
    }

    @Test("Empty input stays empty")
    func empty() {
        #expect(DeterministicCleanup.clean("") == "")
    }

    /// A dot inside a word isn't the end of a sentence, and a digit isn't a letter
    /// waiting to be capitalized.
    @Test("Only a terminator followed by a space starts a new sentence", arguments: [
        ("open example.com and run node.js", "Open example.com and run node.js"),
        ("version 3.5 is out", "Version 3.5 is out"),
        ("a citrus fruit, e.g.", "A citrus fruit, e.g."),
        ("we left. 5 people stayed", "We left. 5 people stayed"),
        ("he said \"stop.\" then he left", "He said \"stop.\" Then he left"),
        ("one thing\nanother thing", "One thing\nAnother thing"),
    ])
    func capitalizesOnlySentences(input: String, expected: String) {
        #expect(DeterministicCleanup.clean(input) == expected)
    }

    @Test("A removed filler takes its punctuation with it", arguments: [
        ("Um, hello there", "Hello there"),
        ("I was, um, thinking", "I was, thinking"),
        ("I think so, um.", "I think so."),
        ("Um, uh, let me see", "Let me see"),
        ("It works. Um. Mostly", "It works. Mostly"),
        ("Hmm. That is odd", "That is odd"),
        ("Um.", ""),
    ])
    func fillerPunctuation(input: String, expected: String) {
        #expect(DeterministicCleanup.clean(input) == expected)
    }

    @Test("A filler joined to another word is part of that word", arguments: [
        ("uh-huh that works", "Uh-huh that works"),
        ("uh-oh, it broke", "Uh-oh, it broke"),
    ])
    func hyphenatedFillers(input: String, expected: String) {
        #expect(DeterministicCleanup.clean(input) == expected)
    }

    @Test("A word that starts with a dot keeps the space before it", arguments: [
        ("the .NET runtime", "The .NET runtime"),
        ("about .5 percent", "About .5 percent"),
        ("edit the .env file .", "Edit the .env file."),
    ])
    func leadingDotKeepsItsSpace(input: String, expected: String) {
        #expect(DeterministicCleanup.clean(input) == expected)
    }

    @Test("Formatter protocol conformance returns deterministic id")
    func formatterID() async throws {
        let result = try await DeterministicCleanup().format("um hello", hints: .none)
        #expect(result.formatter == .deterministic)
        #expect(result.text == "Hello")
    }
}

@Suite("Prompt builder")
struct PromptBuilderTests {

    @Test("Instructions forbid answering the transcript")
    func instructionsGuardAgainstAnswering() {
        #expect(PromptBuilder.instructions.contains("NEVER answer"))
    }

    @Test("Vocabulary hints are injected")
    func vocabInjected() {
        let prompt = PromptBuilder.prompt(for: "hello gaithano",
                                          hints: FormattingHints(vocabulary: ["Gaithano", "SwiftUI"]))
        #expect(prompt.contains("Gaithano"))
        #expect(prompt.contains("SwiftUI"))
        #expect(prompt.contains("hello gaithano"))
    }

    @Test("Vocabulary is capped at 50 entries")
    func vocabCapped() {
        let many = (1...100).map { "Word\($0)" }
        let prompt = PromptBuilder.prompt(for: "text", hints: FormattingHints(vocabulary: many))
        #expect(prompt.contains("Word50"))
        #expect(!prompt.contains("Word51"))
    }

    @Test("No-structure hint adds a prose directive")
    func noStructure() {
        let prompt = PromptBuilder.prompt(for: "a b c", hints: FormattingHints(allowStructure: false))
        #expect(prompt.contains("running prose"))
    }

    @Test("Short utterances skip the model")
    func skipsShort() {
        #expect(!PromptBuilder.shouldUseModel(for: "yes please do"))
        #expect(PromptBuilder.shouldUseModel(for: "this one has plenty of words to format"))
    }

    @Test("Surrounding text forces the model even for short utterances")
    func forcesWithContext() {
        #expect(PromptBuilder.shouldUseModel(for: "bought milk", hasSurroundingText: true))
        #expect(PromptBuilder.shouldUseModel(for: "hi", hasSurroundingText: true))
        // Without surrounding text the length rule still applies.
        #expect(!PromptBuilder.shouldUseModel(for: "bought milk", hasSurroundingText: false))
    }
}

@Suite("Text repair")
struct TextRepairTests {

    @Test("Collapses a doubled 'the'")
    func doubledThe() {
        #expect(TextRepair.removeAccidentalDuplicates("this is the the answer") == "this is the answer")
        #expect(TextRepair.removeAccidentalDuplicates("I I think and and we we go") == "I think and we go")
    }

    @Test("Keeps first word's casing")
    func casing() {
        #expect(TextRepair.removeAccidentalDuplicates("The the cat") == "The cat")
    }

    @Test("Collapses triples")
    func triple() {
        #expect(TextRepair.removeAccidentalDuplicates("the the the end") == "the end")
    }

    @Test("Leaves grammatical doubling of unlisted words alone")
    func leavesValidDoubling() {
        // "that that" can be valid, so it's not in the safe list.
        #expect(TextRepair.removeAccidentalDuplicates("I know that that works") == "I know that that works")
    }

    /// These are ordinary English, and collapsing the pair loses a word.
    @Test("Keeps a doubled word that is grammatical")
    func keepsGrammaticalDoubles() {
        for sentence in ["I told you you could do it", "What it is is a mess", "what it was was a mess",
                         "I'll log in in the morning", "turn it on on Monday", "I can't believe it it's huge",
                         "the man I spoke to to get this", "what those are are copies",
                         "the one I asked for for Monday", "who I came with with the kids", "it was so so good",
                         "after this this will work"] {
            #expect(TextRepair.removeAccidentalDuplicates(sentence) == sentence)
        }
    }

    /// Two list items that end and start with the same word are two lines, not a stutter.
    @Test("A repeat across a line break is not a duplicate")
    func repeatAcrossLines() {
        #expect(TextRepair.removeAccidentalDuplicates("Ask who and\nAnd when") == "Ask who and\nAnd when")
    }

    @Test("Does not touch distinct adjacent words")
    func distinctWords() {
        #expect(TextRepair.removeAccidentalDuplicates("the cat sat") == "the cat sat")
    }
}

@Suite("Cursor merge join")
struct CursorMergeTests {

    @Test("Adds a single space joining a split sentence")
    func addsSpace() {
        // User released the key after "and", then dictated the rest.
        #expect(TextRepair.joinAtCursor("bought some milk", precedingText: "I went to the store and")
                == " bought some milk")
    }

    @Test("No leading space at the start of an empty field")
    func noSpaceAtStart() {
        #expect(TextRepair.joinAtCursor("Hello there", precedingText: nil) == "Hello there")
        #expect(TextRepair.joinAtCursor("Hello there", precedingText: "") == "Hello there")
    }

    @Test("No extra space when the field already ends with whitespace")
    func noDoubleSpace() {
        #expect(TextRepair.joinAtCursor("world", precedingText: "hello ") == "world")
        #expect(TextRepair.joinAtCursor("next line", precedingText: "prior\n") == "next line")
    }

    @Test("Normalizes a leading space the model added (idempotent)")
    func normalizesModelSpace() {
        #expect(TextRepair.joinAtCursor("  bought milk", precedingText: "I went and") == " bought milk")
        #expect(TextRepair.joinAtCursor("  bought milk", precedingText: "I went and ") == "bought milk")
    }

    @Test("Glues tight before closing punctuation")
    func gluesPunctuation() {
        #expect(TextRepair.joinAtCursor(", he said", precedingText: "Well") == ", he said")
        #expect(TextRepair.joinAtCursor("? really", precedingText: "you think so") == "? really")
    }

    @Test("No space after an opening bracket or quote")
    func gluesAfterOpeners() {
        #expect(TextRepair.joinAtCursor("see below", precedingText: "Results (") == "see below")
        #expect(TextRepair.joinAtCursor("hello", precedingText: "She said “") == "hello")
    }

    @Test("Dictating before existing text keeps a space after the insertion")
    func spaceBeforeFollowingText() {
        #expect(TextRepair.joinAtCursor("big", precedingText: "Hello ", followingText: "world") == "big ")
        #expect(TextRepair.joinAtCursor("Hello", precedingText: nil, followingText: "world") == "Hello ")
        // The seam is already there, or punctuation closes it.
        #expect(TextRepair.joinAtCursor("big", precedingText: "Hello ", followingText: " world") == "big")
        #expect(TextRepair.joinAtCursor("there", precedingText: "Hello ", followingText: ", world") == "there")
        #expect(TextRepair.joinAtCursor("there", precedingText: "Hello ", followingText: nil) == "there")
    }

    @Test("Keeps newline starts without a leading space")
    func keepsNewline() {
        #expect(TextRepair.joinAtCursor("\nNew point", precedingText: "First point") == "\nNew point")
    }

    @Test("Appends a trailing space when the field is unreadable")
    func appendsTrailingSpace() {
        // Electron/web apps: no context, so separate dictations by a trailing space.
        #expect(TextRepair.appendSeparatorSpace("Hello there.") == "Hello there. ")
        #expect(TextRepair.appendSeparatorSpace("no period") == "no period ")
    }

    @Test("Does not double the trailing space or touch newlines/empty")
    func trailingSpaceIdempotent() {
        #expect(TextRepair.appendSeparatorSpace("already ") == "already ")
        #expect(TextRepair.appendSeparatorSpace("line\n") == "line\n")
        #expect(TextRepair.appendSeparatorSpace("") == "")
    }
}

@Suite("Text around the cursor")
struct CursorContextTests {

    /// Accessibility reports the caret in UTF-16 units, where an emoji counts for two.
    @Test("An emoji before the cursor doesn't shift the split")
    func emojiBeforeCursor() {
        let text = "👍👍👍 hello world"
        let cursor = "👍👍👍 hello".utf16.count
        let context = CursorContext.split(text, location: cursor, length: 0, window: 100)
        #expect(context.preceding == "👍👍👍 hello")
        #expect(context.following == " world")
    }

    /// Typing replaces the selection, so it is on neither side of the cursor.
    @Test("Selected text is not the following text")
    func selectionIsNeither() {
        let context = CursorContext.split("say hello world", location: 4, length: 5, window: 100)
        #expect(context.preceding == "say ")
        #expect(context.following == " world")
        let all = CursorContext.split("hello", location: 0, length: 5, window: 100)
        #expect(all.preceding == nil)
        #expect(all.following == nil)
    }

    @Test("Each side is capped, and a range outside the text is clamped")
    func bounds() {
        let context = CursorContext.split("abcdefgh", location: 4, length: 0, window: 2)
        #expect(context.preceding == "cd")
        #expect(context.following == "ef")
        #expect(CursorContext.split("abc", location: 99, length: 5, window: 10).preceding == "abc")
        #expect(CursorContext.split("abc", location: -1, length: .max, window: 10).following == nil)
    }
}

@Suite("Local server response handling")
struct LocalServerParsingTests {

    @Test("Strips a balanced reasoning block")
    func stripsBalanced() {
        #expect(TextRepair.stripReasoningTags("<think>let me fix grammar</think>Hello there.") == "Hello there.")
    }

    @Test("Keeps the answer after a lone closing tag")
    func loneClose() {
        #expect(TextRepair.stripReasoningTags("planning...</think>The final text.") == "The final text.")
    }

    @Test("Drops an unterminated scratchpad")
    func loneOpen() {
        #expect(TextRepair.stripReasoningTags("Clean text.<think>oops truncated") == "Clean text.")
    }

    @Test("Leaves normal text untouched")
    func noTags() {
        #expect(TextRepair.stripReasoningTags("Just a normal sentence.") == "Just a normal sentence.")
    }

    @Test("Strips harmony/channel reasoning (heretic Gemma)")
    func channelFormat() {
        let raw = "<|channel>thought\nThinking Process:\n1. fix grammar\n2. keep swearing<channel|>He and I were gonna fix this shit, but we didn't have time."
        #expect(TextRepair.stripReasoningTags(raw) == "He and I were gonna fix this shit, but we didn't have time.")
    }

    @Test("Strips gpt-oss harmony channels and trailing tokens")
    func harmonyFinalChannel() {
        let raw = "<|channel|>analysis<|message|>let me think<|end|><|start|>assistant<|channel|>final<|message|>The final text.<|end|>"
        #expect(TextRepair.stripReasoningTags(raw) == "The final text.")
    }

    @Test("Normalizes OpenAI base URLs")
    func normalizesURL() {
        #expect(TextRepair.normalizedOpenAIBase("http://localhost:1234") == "http://localhost:1234/v1")
        #expect(TextRepair.normalizedOpenAIBase("http://localhost:1234/v1/") == "http://localhost:1234/v1")
        #expect(TextRepair.normalizedOpenAIBase("http://localhost:11434") == "http://localhost:11434/v1")
        #expect(TextRepair.normalizedOpenAIBase("not-a-url") == nil)
    }
}

@Suite("Mid-sentence continuation casing")
struct ContinuationCasingTests {

    @Test("Lowercases a mid-sentence continuation")
    func lowercasesMidSentence() {
        #expect(TextRepair.lowercaseContinuationIfMidSentence("Bought some milk", precedingText: "I went to the store and")
                == "bought some milk")
    }

    @Test("Keeps the capital after a finished sentence")
    func keepsAfterTerminator() {
        #expect(TextRepair.lowercaseContinuationIfMidSentence("Then we left.", precedingText: "We arrived.")
                == "Then we left.")
    }

    @Test("Keeps the capital on a fresh line")
    func keepsAfterNewline() {
        #expect(TextRepair.lowercaseContinuationIfMidSentence("Second item", precedingText: "First item\n")
                == "Second item")
    }

    @Test("Never lowercases 'I' or its contractions")
    func keepsI() {
        #expect(TextRepair.lowercaseContinuationIfMidSentence("I think so", precedingText: "and honestly")
                == "I think so")
        #expect(TextRepair.lowercaseContinuationIfMidSentence("I'm sure", precedingText: "and")
                == "I'm sure")
    }

    @Test("Keeps all-caps acronyms capitalized")
    func keepsAcronym() {
        #expect(TextRepair.lowercaseContinuationIfMidSentence("NASA confirmed it", precedingText: "according to")
                == "NASA confirmed it")
    }

    @Test("Keeps a word whose capitals are its spelling")
    func keepsMixedCase() {
        #expect(TextRepair.lowercaseContinuationIfMidSentence("GitHub is down", precedingText: "I think")
                == "GitHub is down")
        #expect(TextRepair.lowercaseContinuationIfMidSentence("Mostly fine", precedingText: "it is")
                == "mostly fine")
    }

    @Test("Keeps the user's own dictionary spelling")
    func keepsDictionaryTerms() {
        #expect(TextRepair.lowercaseContinuationIfMidSentence("Gaithano is ready", precedingText: "I think",
                                                              keeping: ["Gaithano"]) == "Gaithano is ready")
        // A term that merely starts the same way doesn't protect the word.
        #expect(TextRepair.lowercaseContinuationIfMidSentence("Mayor said so", precedingText: "I think",
                                                              keeping: ["May"]) == "mayor said so")
    }

    @Test("No preceding text leaves casing untouched")
    func noPreceding() {
        #expect(TextRepair.lowercaseContinuationIfMidSentence("Hello", precedingText: nil) == "Hello")
    }
}

@Suite("Prompt context merge")
struct PromptContextTests {

    @Test("Instructions fix grammar and duplicates")
    func instructionsCoverGrammar() {
        #expect(PromptBuilder.instructions.contains("subject-verb agreement"))
        #expect(PromptBuilder.instructions.contains("Duplicated words"))
        #expect(PromptBuilder.instructions.contains("Scaffolding is NOT the same as hedges, swearing, or slang"))
    }

    /// Parakeet hands over near-uncased text, so casing is the formatter's job and
    /// the instruction has to be explicit about it — not a clause on a punctuation line.
    @Test("Instructions spell out capitalization")
    func instructionsCoverCapitalization() {
        #expect(PromptBuilder.instructions.contains("Capitalize the first word of every sentence"))
        #expect(PromptBuilder.instructions.contains("Never return all-lowercase text"))
    }

    /// A speaker who says "scratch that" has already told you what they want; leaving
    /// it in means they have to go delete it by hand, which is the thing dictation was
    /// supposed to save them. The model wouldn't do this on its own — the boundary
    /// against acting on transcript content reads as an argument against it — so the
    /// rule and its carve-out have to be stated together or the fix half-lands.
    @Test("Instructions handle retractions without loosening the never-act rail")
    func instructionsCoverRetractions() {
        #expect(PromptBuilder.instructions.contains("Retractions"))
        #expect(PromptBuilder.instructions.contains("scratch that"))
        #expect(PromptBuilder.instructions.contains("NEVER answer"))
        #expect(PromptBuilder.instructions.contains("edits to the words in front of you rather than tasks"))
    }

    /// With thinking disabled — which is how the Claude CLI formatter runs, because it
    /// takes the call from ~16s to ~1.5s — a transcript that reads as a command made
    /// the model refuse and explain itself, cleaned text and all. That preamble goes
    /// straight into the user's document. Naming refusal as the wrong answer is what
    /// fixed it, so the wording is pinned.
    @Test("Instructions forbid refusing outright, not just answering")
    func instructionsForbidRefusal() {
        #expect(PromptBuilder.instructions.contains("NEVER refuse"))
        #expect(PromptBuilder.instructions.contains("you are not its audience"))
        #expect(PromptBuilder.instructions.contains("is a WRONG answer even when it comes with the cleaned text attached"))
    }

    /// The merge block used to say "output ONLY the new words to append", which a
    /// non-reasoning pass reads as licence to trim: "This is a test of the dictation
    /// system" came back as "test of the dictation system", with unrelated text before
    /// the cursor. Losing the opening words of a dictation is invisible until you
    /// re-read what you wrote, so the block now leads with keeping every word and
    /// scopes deduplication to a literal repeat.
    @Test("The merge block insists on the whole dictation")
    func mergeBlockKeepsEveryWord() {
        let prompt = PromptBuilder.prompt(for: "this is a test",
                                          hints: FormattingHints(precedingText: "Earlier text."))
        #expect(prompt.contains("Your output is the dictation, WHOLE"))
        #expect(prompt.contains("Do NOT drop its opening words"))
        #expect(prompt.contains("CONTEXT ONLY"))
        // The narrow dedup carve-out has to stay narrow, and stay present.
        #expect(prompt.contains("literally re-say the words"))
        #expect(!prompt.contains("output ONLY the new words to append"))
    }

    @Test("Preceding text is injected for merge")
    func precedingInjected() {
        let prompt = PromptBuilder.prompt(for: "and then we left",
                                          hints: FormattingHints(precedingText: "We went to the store"))
        #expect(prompt.contains("the cursor sits right after this"))
        #expect(prompt.contains("We went to the store"))
    }

    @Test("No merge section when there's no preceding text")
    func noPrecedingNoSection() {
        let prompt = PromptBuilder.prompt(for: "hello there", hints: .none)
        #expect(!prompt.contains("before the cursor"))
    }
}

@Suite("Stats")
struct StatsTests {

    @Test("Word count ignores extra whitespace")
    func wordCount() {
        #expect(DictationStats.wordCount("  hello   world \n foo ") == 3)
        #expect(DictationStats.wordCount("") == 0)
    }

    @Test("WPM is words over minutes; zero duration is safe")
    func wpm() {
        #expect(DictationStats.wordsPerMinute(words: 120, duration: 60) == 120)
        #expect(DictationStats.wordsPerMinute(words: 10, duration: 0) == 0)
    }
}

@Suite("Agent handoff prompt")
struct AgentHandoffPromptTests {
    @Test("Saying \"agent\" first is a request; mentioning agents isn't")
    func spokenRequest() {
        #expect(AgentHandoff.spokenRequest(in: "Agent, change the model to Opus 5.5 on medium effort.")
                == "Change the model to Opus 5.5 on medium effort.")
        #expect(AgentHandoff.spokenRequest(in: "hey agent turn off the lights") == "Turn off the lights")
        #expect(AgentHandoff.spokenRequest(in: "Agents should probably run in parallel") == nil)
        #expect(AgentHandoff.spokenRequest(in: "The agent bubble shrinks slowly") == nil)
        #expect(AgentHandoff.spokenRequest(in: "Agent.") == nil)
        #expect(AgentHandoff.spokenRequest(in: "agent stop") == nil)
    }

    /// Each of these is a sentence about an agent. Matching them would run the rest of
    /// the sentence as a command.
    @Test("A longer word that starts with \"agent\" is dictation", arguments: [
        "Agent's report is late again", "Agent-based modelling is hard to explain",
        "Agent’s fees are due on Friday",
    ])
    func agentInsideAWord(text: String) {
        #expect(AgentHandoff.spokenRequest(in: text) == nil)
    }

    @Test("The handoff note extends the base instructions without changing them")
    func appendsToBase() {
        let full = AgentHandoff.instructions()
        #expect(full.hasPrefix(PromptBuilder.instructions))
        #expect(full.contains(AgentHandoff.toolName))
    }

    /// The line that keeps a note to a roommate from turning the lights off.
    @Test("The note keeps text meant for people as text, and defaults to typing")
    func guardsAgainstMisfires() {
        #expect(AgentHandoff.promptNote.contains("turn off the lights when you leave"))
        #expect(AgentHandoff.promptNote.contains("A question is text to be typed"))
        #expect(AgentHandoff.promptNote.contains("When unsure, return the cleaned text"))
    }

    /// Haiku explained its routing decision in the reply itself, and the reply is what
    /// gets typed. Both halves of the fix are pinned: the rule, and the forced tool.
    @Test("The model may not narrate the handoff, and a forced reply goes through type_text")
    func noNarration() {
        #expect(AgentHandoff.promptNote.contains("Never mention the tool"))
        #expect(AgentHandoff.instructions(forced: true).contains(AgentHandoff.typeToolName))
        #expect(!AgentHandoff.instructions().contains(AgentHandoff.typeToolName))
    }
}
