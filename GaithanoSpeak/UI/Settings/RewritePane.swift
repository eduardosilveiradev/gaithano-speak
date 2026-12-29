import SwiftUI
import SpeakCore

/// Settings › Rewrite: how to start one, the list of rewrites, and where the text goes.
struct RewritePane: View {
    @Bindable var environment: AppEnvironment
    @State private var expanded: String?

    private var settings: AppSettings { environment.settings }

    var body: some View {
        Section {
            LabeledContent("Rewrite selected text") {
                ShortcutRecorder(environment: environment, shortcut: settings.rewriteShortcut, action: .rewrite) {
                    environment.updateSetting(\.rewriteShortcut, $0)
                }
            }
            Text("Select text in any app, press the shortcut and pick a rewrite. Or hold left ⌃⌥ while the menu is open and say the change, like “make it friendlier”.")
                .font(.caption).foregroundStyle(.secondary)
            Text("You can also right-click the text and choose “Rewrite with Gaithano Speak”, which macOS may put under Services. Some apps draw their own right-click menu and leave it out; use the shortcut there.")
                .font(.caption).foregroundStyle(.secondary)
            destination
        }

        Section {
            ForEach(Array(settings.rewriteStyles.enumerated()), id: \.element.id) { index, style in
                DisclosureGroup(isExpanded: isExpanded(style.id)) {
                    editor(style, index: index)
                } label: {
                    HStack {
                        Text(style.name.isEmpty ? "Untitled" : style.name)
                        Spacer()
                        if style.shortcut.isSet {
                            Text(style.shortcut.displayName).foregroundStyle(.secondary)
                        } else if index >= RewriteStyle.menuLimit {
                            Text("Not in the menu").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            HStack {
                Button("Add Rewrite") {
                    let new = RewriteStyle(name: "", instruction: "")
                    environment.updateSetting(\.rewriteStyles, settings.rewriteStyles + [new])
                    expanded = new.id
                }
                Spacer()
                if settings.rewriteStyles != RewriteStyle.defaults {
                    Button("Restore Defaults") { environment.updateSetting(\.rewriteStyles, RewriteStyle.defaults) }
                        .help("Replaces your list with the original six")
                }
            }
        } header: {
            Text("Rewrites")
        } footer: {
            Text("The menu shows the first nine, on keys 1 to 9.")
        }
    }

    @ViewBuilder private var destination: some View {
        switch settings.preferredFormatter {
        case .claude:
            Label("The text you rewrite is sent to Anthropic, because Claude is your formatter. Change that under Formatting.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        case .localServer:
            Text("Uses the local server set up under Formatting.")
                .font(.caption).foregroundStyle(.secondary)
        default:
            if FoundationModelFormatter.isAvailable() {
                Text("Uses Apple Intelligence on this Mac. The text isn’t sent anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label("Needs a model. Turn on Apple Intelligence, or pick another formatter under Formatting.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private func editor(_ style: RewriteStyle, index: Int) -> some View {
        TextField("Name", text: field(style.id, \.name))
        TextField("What to change", text: field(style.id, \.instruction), axis: .vertical)
            .lineLimit(2...6)
        LabeledContent("Shortcut, without the menu") {
            ShortcutRecorder(environment: environment, shortcut: style.shortcut,
                             action: .rewriteWith(styleID: style.id)) { new in
                edit(style.id) { $0.shortcut = new }
            }
        }
        HStack {
            Button("Move Up") { move(index, by: -1) }.disabled(index == 0)
            Button("Move Down") { move(index, by: 1) }.disabled(index == settings.rewriteStyles.count - 1)
            Spacer()
            Button("Delete", role: .destructive) {
                environment.updateSetting(\.rewriteStyles, settings.rewriteStyles.filter { $0.id != style.id })
            }
        }
    }

    private func isExpanded(_ id: String) -> Binding<Bool> {
        Binding(get: { expanded == id }, set: { expanded = $0 ? id : nil })
    }

    private func field(_ id: String, _ path: WritableKeyPath<RewriteStyle, String>) -> Binding<String> {
        Binding(get: { settings.rewriteStyles.first { $0.id == id }?[keyPath: path] ?? "" },
                set: { new in edit(id) { $0[keyPath: path] = new } })
    }

    private func edit(_ id: String, _ change: (inout RewriteStyle) -> Void) {
        var styles = settings.rewriteStyles
        guard let i = styles.firstIndex(where: { $0.id == id }) else { return }
        change(&styles[i])
        environment.updateSetting(\.rewriteStyles, styles)
    }

    private func move(_ index: Int, by step: Int) {
        var styles = settings.rewriteStyles
        guard styles.indices.contains(index), styles.indices.contains(index + step) else { return }
        styles.swapAt(index, index + step)
        environment.updateSetting(\.rewriteStyles, styles)
    }
}
