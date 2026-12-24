import Foundation
import SpeakCore

/// Answers a circled-region question through the Anthropic Messages API, streaming,
/// with the region as an image block and `start_agent_mode` on offer.
///
/// The same model and key as the dictation formatter: one model decides where every
/// utterance goes, so a question about the screen and a sentence to type are judged by
/// the same thing. Separate from the `TalkProvider` family because it has a second
/// outcome they don't — the handoff — and folding that into their `String` return would
/// make every other provider pretend it might happen.
struct AnthropicTalkProvider {
    enum Reply {
        case answer(String)
        case agentHandoff
    }

    var timeout: TimeInterval = 30

    func answer(_ request: TalkRequest,
                model alias: String,
                apiKey: String,
                offerHandoff: Bool,
                onDelta: @escaping @Sendable (String) -> Void) async throws -> Reply {
        let model = AnthropicAPIFormatter.modelID(for: alias)
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 1024,
            "stream": true,
            "system": request.systemPrompt,
            "messages": Self.messages(for: request),
        ]
        if offerHandoff { body["tools"] = [AnthropicAPIFormatter.handoffTool] }
        body.merge(AnthropicAPIFormatter.thinkingFields(for: model)) { $1 }

        var urlRequest = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeout
        urlRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        urlRequest.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        urlRequest.setValue("application/json", forHTTPHeaderField: "content-type")
        urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: urlRequest)
        } catch let error as URLError where error.code == .timedOut {
            throw TalkError.timedOut
        } catch {
            throw TalkError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw TalkError.underlying("no HTTP response") }
        guard (200..<300).contains(http.statusCode) else {
            var raw = Data()
            for try await byte in bytes where raw.count < 2048 { raw.append(byte) }
            // The body is the API's error JSON. It never echoes the key.
            throw TalkError.http(http.statusCode, String(decoding: raw.prefix(300), as: UTF8.self))
        }

        var full = ""
        do {
            for try await line in bytes.lines {
                guard line.hasPrefix("data:"),
                      let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces).data(using: .utf8),
                      let event = try? JSONDecoder().decode(StreamEvent.self, from: data) else { continue }
                switch event.type {
                case "content_block_start" where event.content_block?.type == "tool_use":
                    // Checked by name: the handoff is the only tool offered, and a call to
                    // anything else is a malformed reply rather than a handoff.
                    if offerHandoff, event.content_block?.name == AgentHandoff.toolName { return .agentHandoff }
                case "content_block_delta" where event.delta?.type == "text_delta":
                    if let text = event.delta?.text {
                        full += text
                        onDelta(text)
                    }
                default:
                    break
                }
            }
        } catch {
            // The connection dropped. What arrived is already on screen, so keep it, as
            // `streamSSE` does; only fail if nothing did.
            if full.isEmpty { throw TalkError.underlying(error.localizedDescription) }
        }
        let trimmed = full.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TalkError.emptyResponse }
        return .answer(trimmed)
    }

    /// The thread as Messages API turns. Only the newest user turn carries the image —
    /// the earlier ones already had theirs when they were asked.
    private static func messages(for request: TalkRequest) -> [[String: Any]] {
        var turns: [[String: Any]] = request.thread.dropLast().map {
            ["role": $0.role == .user ? "user" : "assistant", "content": $0.text]
        }
        var content: [[String: Any]] = []
        if let jpeg = request.context.screenshotJPEG {
            content.append(["type": "image",
                            "source": ["type": "base64", "media_type": "image/jpeg",
                                       "data": jpeg.base64EncodedString()]])
        }
        content.append(["type": "text", "text": request.thread.last?.text ?? ""])
        turns.append(["role": "user", "content": content])
        return turns
    }

    private struct StreamEvent: Decodable {
        struct Block: Decodable { let type: String; let name: String? }
        struct Delta: Decodable { let type: String?; let text: String? }
        let type: String
        let content_block: Block?
        let delta: Delta?
    }
}
