import SwiftUI
import SpeakCore

/// The settings window: a sidebar of sections, like System Settings, each a grouped
/// form. Every existing preference is here; what changed is where it lives.
struct SettingsView: View {
    @Bindable var environment: AppEnvironment
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @State private var serverTest: String?
    @State private var speechTestRunning = false
    @State private var pane: Pane

    init(environment: AppEnvironment, pane: Pane = .dictation) {
        self.environment = environment
        _pane = State(initialValue: pane)
    }

    enum Pane: String, CaseIterable, Identifiable {
        case general, dictation, formatting, appStyles, snippets, rewrite, circle, agents, speech, dictionary
        var id: String { rawValue }

        var title: String {
            switch self {
            case .general: "General"
            case .dictation: "Dictation"
            case .formatting: "Formatting"
            case .appStyles: "App styles"
            case .snippets: "Snippets"
            case .rewrite: "Rewrite"
            case .circle: "Circle to ask"
            case .agents: "Agents"
            case .speech: "Speech"
            case .dictionary: "Dictionary"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .dictation: "mic"
            case .formatting: "text.alignleft"
            case .appStyles: "macwindow.on.rectangle"
            case .snippets: "text.insert"
            case .rewrite: "pencil.line"
            case .circle: "circle.dashed"
            case .agents: "square.grid.2x2"
            case .speech: "speaker.wave.2"
            case .dictionary: "book.closed"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { pane in
                Label(pane.title, systemImage: pane.symbol).tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 180, max: 220)
        } detail: {
            Form { detail }
                .formStyle(.grouped)
                .navigationTitle(pane.title)
        }
        .frame(minWidth: 680, minHeight: 500)
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case .general: generalPane
        case .dictation: dictationPane
        case .formatting: formattingPane
        case .appStyles: AppStylesPane(environment: environment)
        case .snippets: SnippetsPane(environment: environment)
        case .rewrite: RewritePane(environment: environment)
        case .circle: circlePane
        case .agents: agentsPane
        case .speech: speechSection
        case .dictionary: dictionaryPane
        }
    }

    // MARK: Panes

    @ViewBuilder private var generalPane: some View {
        Section {
            Toggle("Open at login", isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in
                    LaunchAtLogin.set(newValue)
                    environment.updateSetting(\.launchAtLogin, newValue)
                }
        }
        Section("Speech recognition") {
            LabeledContent("Model", value: EngineID.parakeet.displayName)
            statusRow
        }
    }

    @ViewBuilder private var dictationPane: some View {
        Section("Shortcut") {
            LabeledContent("Hold to talk") { ShortcutKeys() }
            Toggle("Double-tap for hands-free", isOn: bind(\.handsFreeEnabled))
            Toggle("Say “okay, stop” to finish hands-free", isOn: bind(\.voiceStopEnabled))
            Text("Listening starts the instant you press the keys, so other apps’ shortcuts on left ⌃⌥ start it too. Press esc, or don’t speak, and nothing happens.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            LabeledContent("Paste the last dictation") {
                ShortcutRecorder(environment: environment, shortcut: environment.settings.pasteLastShortcut,
                                 action: .pasteLast) {
                    environment.updateSetting(\.pasteLastShortcut, $0)
                }
            }
            Text("If you dictated in the wrong place, click where you want the text and press this shortcut.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("While you talk") {
            Toggle("Play start and stop sounds", isOn: bind(\.playSounds))
            Toggle("Pause music and video", isOn: bind(\.pauseAudioWhileListening))
            Text("Sends the play/pause key only when something is actually playing, so it never starts music that was off.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var formattingPane: some View {
        Section {
            Toggle("Clean up what I say", isOn: bind(\.formattingEnabled))
            Picker("Formatter", selection: bind(\.preferredFormatter)) {
                Text(FormatterID.foundationModel.displayName).tag(FormatterID.foundationModel)
                Text(FormatterID.localServer.displayName).tag(FormatterID.localServer)
                Text(FormatterID.claude.displayName).tag(FormatterID.claude)
                Text(FormatterID.deterministic.displayName).tag(FormatterID.deterministic)
            }
            .disabled(!environment.settings.formattingEnabled)
            if environment.settings.preferredFormatter == .foundationModel && !FoundationModelFormatter.isAvailable() {
                Text("Apple Intelligence is off or unavailable, so basic cleanup is used instead.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        if environment.settings.preferredFormatter == .localServer {
            Section("Local server") { localServerFields }
        }
        if environment.settings.preferredFormatter == .claude {
            Section("Claude") { claudeFormatterFields }
        }
    }

    /// The lasso turns an utterance into a question about what was circled. Where that
    /// question goes — and the picture with it — is the thing this pane has to be
    /// plain about.
    @ViewBuilder private var circlePane: some View {
        Section {
            Toggle("Circle to ask", isOn: bind(\.lassoEnabled))
            Text("Hold ⌃⌥ and drag around something on screen, then ask about it: “what is this”, “fix this”. In hands-free mode, hold ⌥ while you drag.")
                .font(.callout)
            if environment.settings.lassoEnabled && !PermissionsService.screenRecordingGranted {
                HStack {
                    Label("Needs Screen Recording to see what you circle.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Open Settings") { PermissionsService.openScreenRecordingSettings() }
                }
                .font(.caption)
            }
        }
        if environment.settings.preferredFormatter == .claude, AnthropicAPIFormatter.apiKey() != nil {
            Section("Answered by Claude") {
                Text("Your question and the circled region go to Anthropic’s API, using the same model as the Claude formatter (\(environment.settings.formatterClaudeModel)). Only the region you drew is sent, never the rest of the screen.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Section("Answered by") {
                Picker("Provider", selection: bind(\.talkProvider)) {
                    ForEach(TalkProviderID.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                switch environment.settings.talkProvider {
                case .vertexGemini: vertexFields
                case .claudeCode: claudeTalkFields
                case .localServer:
                    Text("Uses the local server from Formatting. Nothing leaves your Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(environment.settings.talkProvider.isCloud
                     ? "The circled region and your question are sent to \(environment.settings.talkProvider.destinationPhrase) with each question."
                     : "The circled region and your question stay on your Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var agentsPane: some View {
        Section {
            Toggle("Let dictation start agents", isOn: bind(\.agentHandoffEnabled))
            Text("To send something to an agent, start with “Agent,” or press Shift while you hold ⌃⌥. With the Claude formatter and an API key, requests to do something in apps, the browser or your home can also go to an agent on their own; you get 1.5 seconds to type them instead.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Time to cancel", selection: bind(\.agentHandoffDelay)) {
                Text("None").tag(0.0)
                Text("1.5 seconds").tag(1.5)
                Text("3 seconds").tag(3.0)
            }
            .pickerStyle(.segmented)
            .disabled(!environment.settings.agentHandoffEnabled)
        }
        Section("Running agents") {
            Text("Agents work in the bottom-right corner while you keep dictating, up to three at a time. Hover the corner to see their steps and approve anything that needs you; Y and N answer only while it’s open.")
                .font(.caption).foregroundStyle(.secondary)
            if ClaudeCLIFormatter.resolveExecutable(explicitPath: environment.settings.formatterClaudePath) == nil {
                Label("Can’t find the `claude` command, so no agent can start. Install Claude Code, or set its path under Formatting.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var dictionaryPane: some View {
        Section {
            Toggle("Learn terms from corrections", isOn: bind(\.dictionaryLearningEnabled))
            Text("When the formatter fixes the same name or acronym a few times, it becomes a dictionary entry, so the fix happens instantly next time.")
                .font(.caption).foregroundStyle(.secondary)

            if environment.settings.dictionaryLearningEnabled {
                Toggle("Add new spellings without asking", isOn: bind(\.dictionaryLearningAutoAccept))
                // The honest version of what this trades away. Capitalisation is
                // visible when it's wrong; a swapped word reads as correct to the
                // person who meant to say it.
                Text(environment.settings.dictionaryLearningAutoAccept
                     ? "Words that change spelling, like “gee are dee bee” → “GRDB”, are added on their own. A wrong one keeps replacing that word until you delete it."
                     : "Capitalisation fixes are added on their own. Anything that changes a word’s spelling waits for you in the Dictionary window.")
                    .font(.caption).foregroundStyle(.secondary)
                if !environment.learnedSuggestions.isEmpty {
                    Text("^[\(environment.learnedSuggestions.count) suggestion](inflect: true) waiting in the Dictionary window.")
                        .font(.caption)
                }
            }
        }
        if environment.settings.dictionaryLearningEnabled {
            Section {
                Button("Forget everything learned", role: .destructive) {
                    environment.forgetLearnedTerms()
                }
                .help("Removes learned entries and starts counting from scratch. Entries you added yourself are kept.")
            }
        }
    }

    /// Reading answers aloud.
    ///
    /// Scoped to answers on purpose, and the caption says so: the obvious reading of
    /// "speak responses" in a dictation app is that it will start reciting your
    /// dictation, and someone who switched this on in an open-plan office to find that
    /// out would not switch it on again.
    @ViewBuilder private var speechSection: some View {
        Section {
            Toggle("Read answers out loud", isOn: bind(\.speechEnabled))
            Text("Answers to what you circle, and agents’ results, are spoken when they arrive. Dictation is never read back. esc stops it.")
                .font(.caption).foregroundStyle(.secondary)

            if environment.settings.speechEnabled {
                Picker("Voice engine", selection: bind(\.speechEngine)) {
                    ForEach(SpeechEngineID.allCases, id: \.self) { engine in
                        Text(engine.displayName).tag(engine)
                    }
                }

                switch environment.settings.speechEngine {
                case .system:
                    Text("Uses the voice from System Settings › Accessibility › Spoken Content. Starts instantly and needs nothing installed.")
                        .font(.caption).foregroundStyle(.secondary)

                case .qwen3:
                    Picker("Voice", selection: bind(\.speechVoice)) {
                        ForEach(SpeechVoice.allCases, id: \.self) { voice in
                            Text(voice.displayName).tag(voice)
                        }
                    }
                    Text("Runs Qwen3-TTS locally through MLX — nothing leaves the machine. It needs a Python with `mlx-audio` installed and holds about 4 GB of weights in memory while enabled. The model loads when you start speaking, which takes around 13 seconds the first time; answers before then fall silent rather than waiting.")
                        .font(.caption).foregroundStyle(.secondary)

                    if let found = QwenSpeechOutput.resolveInterpreter(
                        explicit: environment.settings.speechPythonPath) {
                        Label("Using \(found.path)", systemImage: "checkmark.seal")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Label("No Python with mlx-audio found. Name one below, or answers stay silent.",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    TextField("Python path (blank = find it automatically)",
                              text: bind(\.speechPythonPath))
                        .textFieldStyle(.roundedBorder)
                }

                // Speech otherwise can only be tested by producing a real answer, which
                // is a slow way to find out that a Python path is wrong — and makes a
                // silent voice indistinguishable from a failed answer.
                HStack {
                    Button(speechTestRunning ? "Speaking…" : "Test voice") {
                        speechTestRunning = true
                        environment.speakSample()
                        // Qwen's first utterance includes the ~13s model load.
                        Task {
                            try? await Task.sleep(for: .seconds(3))
                            speechTestRunning = false
                        }
                    }
                    .disabled(speechTestRunning)
                    Text(environment.settings.speechEngine == .qwen3
                         ? "The first one waits for the model to load (~13s)."
                         : "Should be immediate.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // Shown for both engines. Qwen has no speaking-rate control of its
                // own, so this drives playback speed there instead — previously the
                // slider was system-only and a slow Qwen voice had no remedy at all.
                // 100–300 wpm: below 100 is unpleasant, above 300 is past what most
                // people can follow on an unfamiliar sentence.
                Slider(value: bind(\.speechRate), in: 100...300, step: 5) {
                    Text("Speed")
                } minimumValueLabel: {
                    Text("Slow").font(.caption)
                } maximumValueLabel: {
                    Text("Fast").font(.caption)
                }
                Text(environment.settings.speechEngine == .qwen3
                     ? "\(String(format: "%.2f", environment.settings.speechRate / 175.0))× playback speed. 175 is the voice's natural pace."
                     : "\(Int(environment.settings.speechRate)) words per minute.")
                    .font(.caption).foregroundStyle(.secondary)

                Stepper(value: bind(\.speechMaxCharacters), in: 100...4000, step: 100) {
                    Text("Stop after \(environment.settings.speechMaxCharacters) characters")
                }
                Text("A long answer clipped at the nearest sentence. Qwen speaks at about real time, so an unclipped essay is a minute of talking.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The one formatter that uploads dictation. The warning is deliberately blunt
    /// and deliberately not collapsible — a user picking this from a dropdown has no
    /// other cue that the app just stopped being local-first.
    @ViewBuilder private var claudeFormatterFields: some View {
        TextField("Model", text: bind(\.formatterClaudeModel))
            .textFieldStyle(.roundedBorder)
        // Same check the coordinator makes per dictation. Only the yes/no is kept;
        // the key itself never reaches the view.
        if AnthropicAPIFormatter.apiKey() != nil {
            Text(ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"]?.isEmpty == false
                 ? "Using the Anthropic API, with the key from the ANTHROPIC_API_KEY environment variable. Remove the key and this goes back to the `claude` command."
                 : "Using the Anthropic API, with the key from \((AnthropicAPIFormatter.envFile.path as NSString).abbreviatingWithTildeInPath). Remove the key and this goes back to the `claude` command.")
                .font(.caption).foregroundStyle(.secondary)
            Label("Everything you dictate — in every app, not just this one — is sent to Anthropic to be punctuated. That includes anything you'd never paste into a chatbot. The other formatters never leave your Mac.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
            Label("Every dictation is billed per token to the account that owns this API key. The default “haiku” is the fastest; set “sonnet” if it ever softens your swearing or drops a word you meant.",
                  systemImage: "creditcard")
                .font(.caption).foregroundStyle(.orange)
        } else {
        Label("Everything you dictate — in every app, not just this one — is sent to Anthropic to be punctuated. That includes anything you'd never paste into a chatbot, and the CLI keeps a copy of each one on disk under ~/.claude. The other formatters never leave your Mac.",
              systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.orange)
        Label("Expect two to five seconds before your text appears, and every dictation counts against your Claude plan's usage. The default “haiku” is the fastest; set “sonnet” if it ever softens your swearing or drops a word you meant.",
              systemImage: "clock")
            .font(.caption).foregroundStyle(.orange)
        if let path = ClaudeCLIFormatter.discoveredPath, environment.settings.formatterClaudePath.isEmpty {
            Text("Using \(path).")
                .font(.caption).foregroundStyle(.secondary)
        } else if environment.settings.formatterClaudePath.isEmpty {
            Text("Can't find the `claude` command — install it, or type its full path below (`which claude` in Terminal). Until then this falls back to basic cleanup on every utterance.")
                .font(.caption).foregroundStyle(.secondary)
        }
        }
        TextField("CLI path (blank = find it automatically)", text: bind(\.formatterClaudePath))
            .textFieldStyle(.roundedBorder)
    }

    /// Talk on the `claude` CLI. Same binary and same path setting as the `.claude`
    /// formatter — there's one on the machine, so there's one place to point at it.
    @ViewBuilder private var claudeTalkFields: some View {
        TextField("Model", text: bind(\.talkClaudeModel))
            .textFieldStyle(.roundedBorder)
        Label("Your question, anything you had selected, and any screenshot go to Anthropic on your Claude plan, and the CLI keeps a copy of each one on disk under ~/.claude.",
              systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.orange)
        Text("Expect a couple of seconds before the answer starts, and a couple more when a screenshot is attached — it gets saved to a scratch folder and read, which the other providers don't have to do. Set the model to “haiku” for faster, shallower answers.")
            .font(.caption).foregroundStyle(.secondary)
        if ClaudeCLIFormatter.resolveExecutable(explicitPath: environment.settings.formatterClaudePath) == nil {
            Label("Can't find the `claude` command — install it, or type its full path below (`which claude` in Terminal). Until then questions fall through to your local server.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        } else if let path = ClaudeCLIFormatter.discoveredPath,
                  environment.settings.formatterClaudePath.isEmpty {
            Text("Using \(path).")
                .font(.caption).foregroundStyle(.secondary)
        }
        TextField("CLI path (blank = find it automatically)", text: bind(\.formatterClaudePath))
            .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private var vertexFields: some View {
        TextField("Model", text: bind(\.talkModel))
            .textFieldStyle(.roundedBorder)
        TextField("GCP project (blank = your gcloud default)", text: bind(\.vertexProjectID))
            .textFieldStyle(.roundedBorder)
        if GoogleCredentials.isConfigured {
            Label(credentialsCaption, systemImage: "checkmark.seal")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Label("No gcloud credentials found — run `gcloud auth application-default login` in Terminal. Until then, Talk falls back to your local server.",
                  systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var credentialsCaption: String {
        guard let project = GoogleCredentials.defaultProjectID else {
            return "Signed in with gcloud."
        }
        return "Signed in with gcloud (project \(project))."
    }

    @ViewBuilder private var localServerFields: some View {
        TextField("Server URL", text: bind(\.localServerURL))
            .textFieldStyle(.roundedBorder)
        TextField("Model (blank = whatever’s loaded)", text: bind(\.localServerModel))
            .textFieldStyle(.roundedBorder)
        HStack {
            Button("Test connection") { testServer() }
            if let serverTest { Text(serverTest).font(.caption).foregroundStyle(.secondary) }
        }
        Text("Runs on your GPU via LM Studio (:1234) or Ollama (:11434) — fast, private, uncensored. Load a small instruct model and put its id above. Falls back to basic cleanup if the server is unreachable.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func testServer() {
        serverTest = "Checking…"
        let raw = environment.settings.localServerURL
        guard let base = TextRepair.normalizedOpenAIBase(raw),
              let url = URL(string: base + "/models") else {
            serverTest = "Invalid URL"; return
        }
        Task {
            do {
                let (data, resp) = try await URLSession.shared.data(from: url)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                guard code == 200,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let models = json["data"] as? [[String: Any]] else {
                    serverTest = "Reachable, but no model list (HTTP \(code))"; return
                }
                let ids = models.compactMap { $0["id"] as? String }
                serverTest = ids.isEmpty ? "Connected — no models loaded" : "Connected — \(ids.count) model(s)"
            } catch {
                serverTest = "Unreachable — is the server running?"
            }
        }
    }

    @ViewBuilder private var statusRow: some View {
        switch environment.modelManager.status {
        case .ready:
            Label("Model ready", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .downloading(let mb):
            HStack { ProgressView().controlSize(.small); Text("Downloading… \(mb) MB") }
        case .loading:
            HStack { ProgressView().controlSize(.small); Text("Loading model…") }
        case .failed(let msg):
            Label(msg, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        case .notLoaded:
            Button("Download model") { environment.prepareModels() }
        }
    }

    private func bind<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { environment.settings[keyPath: keyPath] },
            set: { environment.updateSetting(keyPath, $0) }
        )
    }
}

/// The chord, drawn as the keys it is.
struct ShortcutKeys: View {
    var body: some View {
        HStack(spacing: 4) {
            ForEach(["left ⌃", "left ⌥"], id: \.self) { key in
                Text(key)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8)
                    .frame(minHeight: 24)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Left Control and left Option")
    }
}
