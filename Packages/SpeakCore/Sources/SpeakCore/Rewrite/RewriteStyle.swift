import Foundation

/// One way to rewrite a selection: a name for the menu and what to tell the model.
public struct RewriteStyle: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var instruction: String
    /// Runs this one straight away, without the menu.
    public var shortcut: KeyShortcut

    public init(id: String = UUID().uuidString, name: String, instruction: String,
                shortcut: KeyShortcut = .none) {
        self.id = id
        self.name = name
        self.instruction = instruction
        self.shortcut = shortcut
    }

    /// The menu is numbered with the keys 1–9.
    public static let menuLimit = 9

    public static let defaults: [RewriteStyle] = [
        RewriteStyle(id: "improve", name: "Improve writing",
                     instruction: "Make it clearer and easier to read. Fix grammar, untangle long sentences and cut words that add nothing. Keep the tone and roughly the same length."),
        RewriteStyle(id: "grammar", name: "Fix spelling and grammar",
                     instruction: "Correct spelling, grammar and punctuation only. Leave every other word as it is."),
        RewriteStyle(id: "shorter", name: "Make shorter",
                     instruction: "Say the same thing in about half the words. Keep every fact, name, number and request."),
        RewriteStyle(id: "formal", name: "Make more formal",
                     instruction: "Make it suitable for a professional email: polite, direct and complete sentences, no slang."),
        RewriteStyle(id: "casual", name: "Make more casual",
                     instruction: "Make it sound like a relaxed message to someone I know well. Contractions are good. Don't add emoji."),
        RewriteStyle(id: "list", name: "Make a bulleted list",
                     instruction: "Turn it into a short bulleted list, one point per line, each line starting with \"- \"."),
    ]
}
