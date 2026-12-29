import Foundation
import SpeakCore

/// Runs a rewrite on the model picked under Formatting.
///
/// The same choice, on purpose: that is where the user decided whether their words may
/// leave the Mac, and a rewrite must not decide it again. So there is no fallback from
/// one model to another either. A failure is reported and the text stays as it was.
@MainActor
struct RewriteModel {
    private let foundation = FoundationModelFormatter()

    /// Basic cleanup isn't a model, so rewriting then uses the one on this Mac.
    private static func engine(_ settings: AppSettings) -> FormatterID {
        switch settings.preferredFormatter {
        case .claude, .localServer: settings.preferredFormatter
        default: .foundationModel
        }
    }

    /// Apple's model has a small context window that the passage has to fit in twice,
    /// once going in and once coming out.
    static func maxCharacters(_ settings: AppSettings) -> Int {
        switch engine(settings) {
        case .claude: 20_000
        case .localServer: 8_000
        default: 4_000
        }
    }

    func prewarm(_ settings: AppSettings) {
        if Self.engine(settings) == .foundationModel { foundation.prewarm() }
    }

    func rewrite(_ passage: String, instruction: String, vocabulary: [String],
                 settings: AppSettings) async throws -> String {
        let system = RewritePrompt.instructions
        let prompt = RewritePrompt.prompt(for: passage, instruction: instruction, vocabulary: vocabulary)
        let reply: String
        switch Self.engine(settings) {
        case .claude:
            if let key = AnthropicAPIFormatter.apiKey() {
                reply = try await AnthropicAPIFormatter(timeout: 90)
                    .complete(system: system, prompt: prompt, model: settings.formatterClaudeModel, apiKey: key)
            } else {
                reply = try await ClaudeCLIFormatter(timeout: 90)
                    .complete(system: system, prompt: prompt,
                              config: .init(model: settings.formatterClaudeModel,
                                            executablePath: settings.formatterClaudePath))
            }
        case .localServer:
            reply = try await LocalServerFormatter(timeout: 90)
                .complete(system: system, prompt: prompt, maxTokens: 4096,
                          config: .init(endpoint: settings.localServerURL, model: settings.localServerModel))
        default:
            reply = try await foundation.complete(system: system, prompt: prompt, timeout: 45)
        }
        guard let text = RewritePrompt.result(from: reply, original: passage) else {
            throw FormattingError.underlying("empty result")
        }
        return text
    }

    /// Why a rewrite failed, for the person waiting on it.
    static func describe(_ error: Error, settings: AppSettings) -> String {
        let name = switch engine(settings) {
        case .claude: "Claude"
        case .localServer: "your local server"
        default: "Apple Intelligence"
        }
        switch error as? FormattingError {
        case .unavailable:
            return "Rewriting needs a model. Turn on Apple Intelligence, or pick another formatter in Settings"
        case .timedOut:
            return "\(name.prefix(1).uppercased() + name.dropFirst()) took too long. Your text hasn’t changed"
        default:
            return "Couldn’t get a rewrite from \(name). Your text hasn’t changed"
        }
    }
}
