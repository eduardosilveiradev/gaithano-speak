import Foundation

/// The life of one rewrite, from the shortcut to the text changing. A pure reducer like
/// `DictationStateMachine`, and separate from it: a rewrite starts from text that is
/// already there, and only borrows the microphone when the user says the change aloud.
public struct RewriteSession: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case idle
        /// Asking the app in front what is selected.
        case reading
        /// The menu is up, with one row highlighted.
        case choosing(highlighted: Int)
        /// The user is saying the change instead of picking one.
        case listening
        case rewriting
        /// Done, and being put in place of the selection.
        case replacing
        /// Done, but the selection can't be replaced safely, so the user decides.
        case presenting
        case notice(String)
    }

    public enum Event: Equatable, Sendable {
        /// The shortcut. The selection still has to be read.
        case requested
        /// One style's own shortcut: no menu, by style id.
        case requestedStyle(String)
        /// The right-click menu, which hands the text over.
        case requestedWithText(String)
        case selectionRead(String?)
        case moved(Int)
        /// A number key. Zero-based.
        case picked(Int)
        /// Return: the highlighted row.
        case confirmed
        case instructionStarted
        case instructionHeard(String)
        /// Esc, silence or a failed transcription ended the spoken change.
        case instructionAbandoned
        case rewritten(String)
        case failed(String)
        case replaced
        /// The selection moved, the app changed, or the text can't be edited.
        case replaceUnsafe
        case dismissed
        /// The user typed or clicked in the app underneath while the menu was up.
        case interrupted
        case insertRequested
        case noticeExpired
    }

    public enum Effect: Equatable, Sendable {
        case readSelection
        case rewrite(String, instruction: String)
        /// Put the text where the selection is, if it still is.
        case replaceSelection(String)
        /// ⌘↩ on the card: put it wherever the cursor is now.
        case insert(String)
        case cancelWork
        case scheduleNoticeDismiss
    }

    public private(set) var state: State = .idle
    /// The text being rewritten, exactly as it was selected.
    public private(set) var selection = ""
    public private(set) var result = ""
    /// What the change is called while it runs. Empty for a spoken one.
    public private(set) var styleName = ""

    /// The style to run as soon as the selection is known, when its own shortcut asked.
    private var directStyle: String?

    /// The styles on offer, in menu order. Set before a request.
    public var styles: [RewriteStyle]
    /// How much text the chosen model can take.
    public var maxCharacters: Int

    public init(styles: [RewriteStyle] = RewriteStyle.defaults, maxCharacters: Int = 20_000) {
        self.styles = styles
        self.maxCharacters = maxCharacters
    }

    /// The rows the menu shows.
    public var menu: [RewriteStyle] { Array(styles.prefix(RewriteStyle.menuLimit)) }

    @discardableResult
    public mutating func handle(_ event: Event) -> [Effect] {
        switch (state, event) {
        // The shortcut again closes the menu, like any other menu's.
        case (.choosing, .requested), (.reading, .requested):
            return end()
        case (.listening, .requested), (.rewriting, .requested), (.replacing, .requested):
            return []
        case (_, .requested):
            reset()
            state = .reading
            return [.readSelection]

        case let (.choosing, .requestedStyle(id)):
            guard let style = styles.first(where: { $0.id == id }) else { return [] }
            return start(style)
        case (.idle, .requestedStyle(let id)), (.notice, .requestedStyle(let id)), (.presenting, .requestedStyle(let id)):
            reset()
            directStyle = id
            state = .reading
            return [.readSelection]

        // A right-click is a new choice of text, whatever the menu was showing. While a
        // change is being spoken or typed out it is ignored, not queued.
        case (.listening, .requestedWithText), (.replacing, .requestedWithText):
            return []
        case let (previous, .requestedWithText(text)):
            reset()
            return (previous == .rewriting || previous == .reading ? [.cancelWork] : []) + open(with: text)

        case let (.reading, .selectionRead(text)):
            return open(with: text ?? "")

        case let (.choosing(row), .moved(step)):
            let count = menu.count
            guard count > 0 else { return [] }
            state = .choosing(highlighted: ((row + step) % count + count) % count)
            return []
        case let (.choosing, .picked(row)), let (.choosing(row), .confirmed):
            return menu.indices.contains(row) ? start(menu[row]) : []
        case (.choosing, .instructionStarted):
            state = .listening
            return []
        case let (.listening, .instructionHeard(instruction)):
            state = .rewriting
            return [.rewrite(selection, instruction: instruction)]
        case (.listening, .instructionAbandoned):
            return end()

        case let (.rewriting, .rewritten(text)):
            guard text != selection else { return notice("Nothing to change") }
            result = text
            state = .replacing
            return [.replaceSelection(text)]
        case let (.rewriting, .failed(reason)):
            return notice(reason)

        case (.replacing, .replaced):
            return end()
        case (.replacing, .replaceUnsafe):
            state = .presenting
            return []

        case (.presenting, .insertRequested):
            let text = result
            return end() + [.insert(text)]

        case (.replacing, .dismissed):
            // The keystrokes are already on their way.
            return []
        case (.listening, .dismissed), (.idle, .dismissed):
            return []
        case (_, .dismissed):
            return end()
        case (.choosing, .interrupted):
            return end()
        case (.notice, .noticeExpired):
            return end()

        default:
            return []
        }
    }

    private mutating func open(with text: String) -> [Effect] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return notice("Select some text first")
        }
        guard text.count <= maxCharacters else {
            return notice("That’s too much text to rewrite at once. Select up to \(maxCharacters.formatted(.number.locale(Locale(identifier: "en_US")))) characters")
        }
        selection = text
        state = .choosing(highlighted: 0)
        if let id = directStyle, let style = styles.first(where: { $0.id == id }) { return start(style) }
        return []
    }

    private mutating func start(_ style: RewriteStyle) -> [Effect] {
        styleName = style.name
        state = .rewriting
        return [.rewrite(selection, instruction: style.instruction)]
    }

    private mutating func notice(_ text: String) -> [Effect] {
        reset()
        state = .notice(text)
        return [.scheduleNoticeDismiss]
    }

    private mutating func end() -> [Effect] {
        let working = state == .rewriting || state == .reading
        reset()
        return working ? [.cancelWork] : []
    }

    private mutating func reset() {
        state = .idle
        selection = ""
        result = ""
        styleName = ""
        directStyle = nil
    }
}
