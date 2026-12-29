import SwiftUI
import SpeakCore

/// Settings › Snippets: say a phrase, get longer text.
struct SnippetsPane: View {
    @Bindable var environment: AppEnvironment
    @State private var expanded: UUID?

    private var snippets: [Snippet] { environment.settings.snippets }

    var body: some View {
        Section {
            Text("Say the phrase while dictating, alone or inside a sentence, and its text is typed instead. The text is added after formatting, so no model sees it.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(snippets) { snippet in
                DisclosureGroup(isExpanded: isExpanded(snippet.id)) {
                    TextField("When I say", text: field(snippet.id, \.trigger), prompt: Text("my address"))
                    TextField("Type", text: field(snippet.id, \.text), axis: .vertical)
                        .lineLimit(2...8)
                    if let warning = warning(for: snippet) {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    HStack {
                        Spacer()
                        Button("Delete", role: .destructive) {
                            environment.updateSetting(\.snippets, snippets.filter { $0.id != snippet.id })
                        }
                    }
                } label: {
                    HStack(spacing: 12) {
                        Text(snippet.trigger.isEmpty ? "New snippet" : "“\(snippet.trigger)”").lineLimit(1)
                        Spacer(minLength: 12)
                        Text(snippet.text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
            }
            Button("Add Snippet") {
                let new = Snippet(trigger: "", text: "")
                environment.updateSetting(\.snippets, snippets + [new])
                expanded = new.id
            }
        }
    }

    /// A one-word phrase goes off every time the word is said, which nobody means.
    private func warning(for snippet: Snippet) -> String? {
        let words = snippet.trigger.split(whereSeparator: \.isWhitespace)
        if snippets.contains(where: { $0.id != snippet.id && !words.isEmpty
            && $0.trigger.lowercased() == snippet.trigger.lowercased() }) {
            return "Another snippet uses this phrase. Only one of them will be typed."
        }
        if words.count == 1 { return "This replaces the word every time you say it. Two or more words are safer." }
        return nil
    }

    private func isExpanded(_ id: UUID) -> Binding<Bool> {
        Binding(get: { expanded == id }, set: { expanded = $0 ? id : nil })
    }

    private func field(_ id: UUID, _ path: WritableKeyPath<Snippet, String>) -> Binding<String> {
        Binding(get: { snippets.first { $0.id == id }?[keyPath: path] ?? "" },
                set: { new in
                    var all = snippets
                    guard let i = all.firstIndex(where: { $0.id == id }) else { return }
                    all[i][keyPath: path] = new
                    environment.updateSetting(\.snippets, all)
                })
    }
}
