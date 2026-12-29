import Foundation
import AppKit
import Observation
import SpeakCore

/// Owns the long-lived objects and wires them together. One instance for the app.
@MainActor
@Observable
final class AppEnvironment {
    let database: AppDatabase
    let engine: FluidAudioEngine
    let modelManager: ModelManager
    let coordinator: RecordingCoordinator
    let fileTranscriber: FileTranscriber
    @ObservationIgnored private var rewriteService: RewriteService?

    private let settingsStore = SettingsStore()
    private let hotkeyMonitor = HotkeyMonitor()
    private let secureWatcher = SecureInputWatcher()
    private let overlay: OverlayPanelController

    // NOTE: no `didSet` here — under the @Observable macro, a stored property's
    // didSet does not reliably fire, so persistence is done explicitly through
    // `applySettings(_:)`. All setting mutations must go through that.
    var settings: AppSettings

    /// The single write path for settings: updates state, persists to disk, and
    /// pushes the change to the coordinator/hotkey.
    func applySettings(_ new: AppSettings) {
        let wasAutoAccepting = settings.dictionaryLearningAutoAccept
        settings = new
        settingsStore.save(new)
        coordinator.updateSettings(new)

        // Turning auto-accept on has to act on the terms already waiting. Otherwise
        // the policy change just filters them out of the suggestion list and they sit
        // there accepted-by-nobody — the user asked for them to be let in.
        if new.dictionaryLearningAutoAccept && !wasAutoAccepting {
            for term in (try? database.pendingLearnedTerms(policy: LearningPolicy(autoAcceptSpelling: false))) ?? [] {
                guard let id = term.id else { continue }
                try? database.acceptLearnedTerm(id: id)
            }
            coordinator.reloadDictionary()
            refreshDictionary()
        }
        refreshLearnedTerms()
    }

    /// Mutate one field and persist. Convenience for SwiftUI bindings.
    func updateSetting<T>(_ keyPath: WritableKeyPath<AppSettings, T>, _ value: T) {
        var copy = settings
        copy[keyPath: keyPath] = value
        applySettings(copy)
    }

    /// Say a sample line with the current voice settings.
    ///
    /// Without this the only way to find out that the Python path is wrong is to ask a
    /// question and notice nothing happened — and a silent voice is indistinguishable
    /// from an answer that failed, which is the worst way to debug either.
    func speakSample() {
        coordinator.speakSample()
    }

    /// Recent dictations for the history view (refreshed on demand).
    var history: [DictationRecord] = []
    /// What the history window is narrowed to. Here rather than in the view, so reopening
    /// the window reloads the list the search field describes.
    var historySearch = ""
    var dictionaryEntries: [DictionaryEntry] = []
    /// Terms the learner wants a decision on. Spelling substitutions only —
    /// casing fixes promote themselves and never appear here.
    var learnedSuggestions: [LearnedTerm] = []
    var stats = AggregateStats()

    /// Auto-show the onboarding window only on a genuine first run. Deliberately
    /// NOT gated on `modelManager.isReady` — the model loads asynchronously and is
    /// always "not ready" at cold start, which used to re-pop onboarding every launch.
    var shouldAutoShowOnboarding: Bool {
        !settings.hasCompletedOnboarding
    }

    /// Whether setup is genuinely incomplete (a required permission is missing).
    /// Drives the manual "Finish Setup…" menu item so the flow stays reachable.
    var needsOnboarding: Bool {
        !PermissionsService.allEssentialGranted
    }

    /// Mark onboarding done so it never auto-pops again.
    func completeOnboarding() {
        updateSetting(\.hasCompletedOnboarding, true)
    }

    /// `preview` is for `UIRenderHarness`: it never opens the user's database.
    init(preview: Bool = false) {
        // Database (fall back to in-memory if the disk store can't open).
        let db = (preview ? nil : try? AppDatabase.onDisk()) ?? (try! AppDatabase.inMemory())
        self.database = db

        let engine = FluidAudioEngine()
        self.engine = engine
        self.modelManager = ModelManager(engine: engine)
        self.fileTranscriber = FileTranscriber(engine: engine)

        let loaded = settingsStore.load()
        self.settings = loaded

        self.coordinator = RecordingCoordinator(
            engine: engine,
            database: db,
            hotkeyMonitor: hotkeyMonitor,
            settings: loaded
        )

        self.overlay = OverlayPanelController(coordinator: coordinator, fleet: coordinator.agents)
        wire()
    }

    private func wire() {
        hotkeyMonitor.onEvent = { [weak self] event in
            // `emit` already dispatches to the main queue before invoking this.
            MainActor.assumeIsolated {
                self?.coordinator.handleHotkey(event)
            }
        }
        hotkeyMonitor.onApprovalEvent = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.coordinator.agents.resolveShown(selected: self.overlay.dock.selectedID, event.decision)
            }
        }
        coordinator.onStateChange = { [weak self] _ in
            self?.refreshOverlays()
        }
        secureWatcher.onChange = { [weak self] active in
            self?.coordinator.setSecureInput(active)
        }
        coordinator.onLearningChanged = { [weak self] _ in
            guard let self else { return }
            self.refreshDictionary()
            self.refreshLearnedTerms()
        }
        coordinator.reloadDictionary()
        refreshLearnedTerms()
    }

    /// Whether the centre overlay has anything to show.
    private var overlayVisible: Bool {
        coordinator.state.showsOverlay || coordinator.showsAnswerPanel || coordinator.lassoPhase != .none
            || coordinator.rewrite.isVisible
    }

    /// Window placement and the hotkey's licences. The views inside observe the
    /// coordinator and the fleet themselves, so nothing here redraws them.
    private func refreshOverlays() {
        overlay.update(visible: overlayVisible)
        let roster = coordinator.agents.roster
        overlay.updateDock(hasRuns: !roster.isEmpty)
        overlay.updateCursors()
        // The licence to swallow three bare letters system-wide: only while the dock
        // is open under the pointer and something in it is actually waiting.
        hotkeyMonitor.setApprovalPending(overlay.dock.expanded
                                         && roster.keyboardApproval(selected: overlay.dock.selectedID) != nil)
    }

    /// Start system monitors once permissions are in place.
    func startMonitoring() {
        hotkeyMonitor.start()
        secureWatcher.start()
        let service = RewriteService { [weak self] text in
            self?.coordinator.requestRewrite(.requestedWithText(text))
        }
        service.register()
        rewriteService = service
        // The spec's "delete expired data on the next launch if an earlier shutdown
        // couldn't". A crash mid-run is exactly when screenshots get left on disk, and
        // it is also the case where nothing else will ever come back for them.
        Task { await coordinator.agentScratch.purgeStale() }
        // The conversation's 15-minute clock. One tick a minute is plenty for a
        // fifteen-minute window, and it costs nothing when no agent has ever run.
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(60))
                coordinator.agents.expireIdle()
            }
        }
        // The waveform samples the mic level, and the dock reads the pointer for hover,
        // so this loop runs fast only while either is on screen.
        Task { @MainActor in
            while true {
                coordinator.pushWaveformSample()
                refreshOverlays()
                let interval: Duration = overlayVisible ? .milliseconds(16)
                    : coordinator.agents.roster.isEmpty ? .milliseconds(100) : .milliseconds(33)
                try? await Task.sleep(for: interval)
            }
        }
    }

    func prepareModels() {
        Task { await modelManager.prepareIfNeeded() }
    }

    // MARK: - Data actions

    func refreshHistory() {
        history = (try? database.recentDictations(search: historySearch)) ?? []
        stats = (try? database.aggregateStats()) ?? AggregateStats()
    }

    func refreshDictionary() {
        dictionaryEntries = (try? database.allDictionaryEntries()) ?? []
    }

    func saveDictionaryEntry(_ entry: DictionaryEntry) {
        try? database.upsert(entry)
        coordinator.reloadDictionary()
        refreshDictionary()
    }

    func deleteDictionaryEntry(id: Int64) {
        try? database.deleteDictionaryEntry(id: id)
        coordinator.reloadDictionary()
        refreshDictionary()
    }

    // MARK: - Learned terms

    func refreshLearnedTerms() {
        learnedSuggestions = (try? database.pendingLearnedTerms(policy: settings.learningPolicy)) ?? []
    }

    func acceptLearnedTerm(id: Int64) {
        try? database.acceptLearnedTerm(id: id)
        coordinator.reloadDictionary()
        refreshDictionary()
        refreshLearnedTerms()
    }

    func dismissLearnedTerm(id: Int64) {
        try? database.dismissLearnedTerm(id: id)
        refreshLearnedTerms()
    }

    /// Throw away everything learning has built, including the entries it promoted.
    /// The user's own dictionary entries are untouched.
    func forgetLearnedTerms() {
        try? database.forgetLearnedTerms()
        coordinator.reloadDictionary()
        refreshDictionary()
        refreshLearnedTerms()
    }

    func deleteDictation(id: Int64) {
        try? database.deleteDictation(id: id)
        refreshHistory()
    }

    // MARK: - Files

    func showTranscriber(_ file: URL? = nil) {
        if let file { fileTranscriber.transcribe(file) }
        WindowManager.present(id: "transcribe", title: "Transcribe a File",
                              size: NSSize(width: 560, height: 460)) {
            TranscribeFileView(transcriber: fileTranscriber)
        }
    }
}
