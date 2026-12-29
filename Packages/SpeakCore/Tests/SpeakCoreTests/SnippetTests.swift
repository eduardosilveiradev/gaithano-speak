import Testing
import Foundation
@testable import SpeakCore

@Suite("Snippets")
struct SnippetTests {
    let expander = SnippetExpander([
        Snippet(trigger: "work address", text: "1 Office Rd"),
        Snippet(trigger: "my work address", text: "2 Desk St, my link"),
        Snippet(trigger: "My link", text: "https://cal.example/$1"),
        Snippet(trigger: "  ", text: "never"),
    ])

    @Test("An utterance that is only a trigger becomes its text, whatever the punctuation",
          arguments: ["my link", "My link.", "my, link!"])
    func whole(_ said: String) {
        #expect(expander.wholeUtterance(said) == "https://cal.example/$1")
    }

    @Test("Inside a sentence, with the rest left alone")
    func inside() {
        #expect(expander.expand("Book here: my link. Thanks!") == "Book here: https://cal.example/$1. Thanks!")
        #expect(expander.wholeUtterance("Book here: my link") == nil)
    }

    @Test("The longer trigger wins, and a snippet's text can't set off another")
    func longest() {
        #expect(expander.expand("Send it to my work address") == "Send it to 2 Desk St, my link")
    }

    @Test("Only whole words")
    func wholeWords() {
        #expect(expander.expand("my linked list") == "my linked list")
        #expect(expander.triggers(in: "my linked list").isEmpty)
    }

    @Test("A trigger the model reworded or dropped is noticed")
    func survived() {
        #expect(expander.survived(from: "send my link", in: "Send my link."))
        #expect(!expander.survived(from: "send my link", in: "Send the link."))
        #expect(!expander.survived(from: "my link and my link", in: "My link."))
        #expect(expander.survived(from: "nothing here", in: "Nothing."))
    }
}

@Suite("App styles")
struct AppStyleTests {
    @Test("The tone and the notes both reach the prompt")
    func directive() {
        let style = AppStyle(bundleID: "a", appName: "A", tone: .formal, notes: " Sign off with Ed. ")
        let p = PromptBuilder.prompt(for: "hi there", hints: FormattingHints(styleDirective: style.directive, keepPhrases: ["my link"]))
        #expect(p.contains("no contractions or slang. Sign off with Ed."))
        #expect(p.contains("word for word wherever they occur: \"my link\"."))
        #expect(p.hasSuffix("Dictation to clean up:\nhi there"))
    }

    @Test("A rule with nothing to say says nothing")
    func empty() {
        #expect(AppStyle(bundleID: "a", appName: "A").directive == nil)
        #expect(AppStyle(bundleID: "a", appName: "A", tone: .basicCleanup, notes: "x").directive == nil)
    }

    @Test("A style runs the model on short text")
    func forcesModel() {
        #expect(!PromptBuilder.shouldUseModel(for: "sounds good"))
        #expect(PromptBuilder.shouldUseModel(for: "sounds good", hasStyle: true))
    }

    @Test("Snippets, styles and app rules survive a save")
    func roundTrip() throws {
        var s = AppSettings.default
        s.snippets = [Snippet(trigger: "sig", text: "Best,\nEd")]
        s.appStyles = [AppStyle(bundleID: "com.apple.mail", appName: "Mail", tone: .formal)]
        let loaded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        #expect(loaded == s)
        #expect(loaded.style(forBundleID: "com.apple.mail")?.tone == .formal)
        #expect(loaded.style(forBundleID: nil) == nil)
    }
}
