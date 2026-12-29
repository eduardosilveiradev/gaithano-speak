import Foundation

/// How dictation should read in one app.
public enum WritingTone: String, Codable, Sendable, CaseIterable {
    case asSpoken
    case formal
    case casual
    case veryCasual
    /// No model: the words as they were said, with fillers and punctuation fixed.
    case basicCleanup

    public var displayName: String {
        switch self {
        case .asSpoken: return "Keep my tone"
        case .formal: return "Formal"
        case .casual: return "Casual"
        case .veryCasual: return "Very casual"
        case .basicCleanup: return "Basic cleanup only"
        }
    }

    var directive: String? {
        switch self {
        case .asSpoken, .basicCleanup: return nil
        case .formal:
            return "Formal. Full sentences, standard punctuation and capitals, no contractions or slang."
        case .casual:
            return "Casual. Contractions, short sentences, relaxed punctuation. Normal capitals."
        case .veryCasual:
            return "Very casual, like a text message. Lowercase throughout, except names and acronyms. Leave out the full stop at the end."
        }
    }
}

/// The user's rule for one app.
public struct AppStyle: Codable, Equatable, Identifiable, Sendable {
    public var bundleID: String
    /// Kept so the list can name an app that is no longer installed.
    public var appName: String
    public var tone: WritingTone
    /// Anything else the model should know when writing in this app.
    public var notes: String

    public var id: String { bundleID }

    public init(bundleID: String, appName: String, tone: WritingTone = .asSpoken, notes: String = "") {
        self.bundleID = bundleID
        self.appName = appName
        self.tone = tone
        self.notes = notes
    }

    /// What the formatter is told, or nil when there is nothing to tell it.
    public var directive: String? {
        guard tone != .basicCleanup else { return nil }
        let parts = [tone.directive, notes.trimmingCharacters(in: .whitespacesAndNewlines)]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
