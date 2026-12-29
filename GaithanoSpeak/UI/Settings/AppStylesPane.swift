import SwiftUI
import AppKit
import UniformTypeIdentifiers
import SpeakCore

/// Settings › App styles: how dictation should read in each app.
struct AppStylesPane: View {
    @Bindable var environment: AppEnvironment

    private var styles: [AppStyle] { environment.settings.appStyles }

    var body: some View {
        Section {
            Text("Choose how your dictation sounds in each app. For example, you can use a formal tone in Mail and a very casual one in Messages.")
                .font(.caption).foregroundStyle(.secondary)
            if !environment.settings.formattingEnabled || environment.settings.preferredFormatter == .deterministic {
                Label("To use app styles, go to Formatting, turn on “Clean up what I say” and choose a formatter other than “Basic cleanup”.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        ForEach(styles) { style in
            Section {
                Picker(selection: tone(style.id)) {
                    ForEach(WritingTone.allCases, id: \.self) { Text($0.displayName).tag($0) }
                } label: {
                    HStack(spacing: 8) {
                        Image(nsImage: Self.icon(for: style.bundleID))
                            .resizable().frame(width: 20, height: 20)
                            .accessibilityHidden(true)
                        Text(style.appName).lineLimit(1)
                    }
                }
                if style.tone != .basicCleanup {
                    TextField("Other instructions", text: notes(style.id), prompt: Text("For example, use British spelling"), axis: .vertical)
                        .lineLimit(1...4)
                }
                HStack {
                    Spacer()
                    Button("Remove", role: .destructive) {
                        environment.updateSetting(\.appStyles, styles.filter { $0.id != style.id })
                    }
                    .accessibilityLabel("Remove \(style.appName)")
                }
            }
        }
        Section {
            Menu("Add an App") {
                ForEach(Self.runningApps(excluding: Set(styles.map(\.bundleID))), id: \.bundleID) { app in
                    Button(app.appName) { add(app) }
                }
                Divider()
                Button("Choose an App…", action: chooseApp)
            }
            .fixedSize()
        }
    }

    private func add(_ style: AppStyle) {
        guard !styles.contains(where: { $0.id == style.id }) else { return }
        environment.updateSetting(\.appStyles, styles + [style])
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url,
              let id = Bundle(url: url)?.bundleIdentifier else { return }
        add(AppStyle(bundleID: id, appName: FileManager.default.displayName(atPath: url.path)))
    }

    private func tone(_ id: String) -> Binding<WritingTone> { field(id, \.tone, default: .asSpoken) }
    private func notes(_ id: String) -> Binding<String> { field(id, \.notes, default: "") }

    private func field<T>(_ id: String, _ path: WritableKeyPath<AppStyle, T>, default fallback: T) -> Binding<T> {
        Binding(get: { styles.first { $0.id == id }?[keyPath: path] ?? fallback },
                set: { new in
                    var all = styles
                    guard let i = all.firstIndex(where: { $0.id == id }) else { return }
                    all[i][keyPath: path] = new
                    environment.updateSetting(\.appStyles, all)
                })
    }

    private static func runningApps(excluding taken: Set<String>) -> [AppStyle] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app in
                guard let id = app.bundleIdentifier, !taken.contains(id) else { return nil }
                return AppStyle(bundleID: id, appName: app.localizedName ?? id)
            }
            .sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }
    }

    private static func icon(for bundleID: String) -> NSImage {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return NSWorkspace.shared.icon(for: .application)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
