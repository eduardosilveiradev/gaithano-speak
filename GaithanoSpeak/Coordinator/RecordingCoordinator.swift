import Foundation
import AppKit
import Observation
import SpeakCore

/// The one object that knows the whole pipeline. Owns the pure state machine and
/// executes its effects against real audio, STT, formatting, insertion, and the DB.
@MainActor
@Observable
final class RecordingCoordinator {
    // Observable surface for the overlay + menu bar.
    private(set) var state: DictationState = .idle
    private(set) var audioLevel: Float = 0
    /// The Talk answer as it streams in, shown in the answer panel. Streaming deltas
    /// deliberately do NOT go through the reducer — they'd flood it and make its
    /// transitions non-deterministic.
    private(set) var answerText: String = ""
    /// Which mode the current (or just-finished) utterance is in, for the overlay.
    private(set) var mode: UtteranceMode = .dictate
    /// Whether the overlay should draw the answer panel. Mirrors the reducer's
    /// `hasAnswer` rather than `state.showsAnswerPanel`, because during a follow-up
    /// the state is `.recording` while the panel must stay on screen.
    private(set) var showsAnswerPanel = false
    /// The lasso being drawn, in global CoreGraphics coordinates, for the overlay.
    private(set) var lassoPoints: [CGPoint] = []
    /// Where the drawn lasso is in its life: being drawn, settled into a highlight while
    /// the question is answered, or fading once the answer (or a handoff) has it.
    private(set) var lassoPhase: LassoPhase = .none
    /// The question the answer panel is answering, for its header.
    private(set) var question = ""
    /// When the handoff window opened, so the card can draw its countdown.
    private(set) var handoffStartedAt: Date?
    /// The request waiting out the handoff window.
    var handoffTask: String? { machine.handoffTask }
    enum LassoPhase: Equatable { case none, drawing, settled, fading }
    /// Earlier turns in this Talk thread, shown beneath the current answer so a
    /// follow-up has visible context. Snapshotted when a question starts rather than
    /// read from `talkThread` live — the thread gains the new answer on completion,
    /// and the panel would then show the current response twice.
    private(set) var talkHistory: [TalkTurn] = []
    /// Whether the in-flight answer has produced its first token. Until it does, the
    /// previous answer stays on screen — a follow-up shouldn't blank the panel it's
    /// asking about, and the first delta is a natural moment to swap.
    private var streamStarted = false

    // Collaborators.
    private var machine = DictationStateMachine()
    private let recorder = AudioRecorder()
    private let engine: any TranscriptionEngine
    private let formatter = FoundationModelFormatter()
    private let localServer = LocalServerFormatter()
    private let deterministic = DeterministicCleanup()
    private let inserter = SmartInserter()
    private let media = MediaPlaybackController()
    private let database: AppDatabase
    private let hotkeyMonitor: HotkeyMonitor
    private let timings = DictationTimings()
    private let credentials = GoogleCredentials()
    private let claudeFormatter = ClaudeCLIFormatter()
    private let handoff = ClaudeCodeHandoff()
    private let localTalk = LocalServerTalkProvider()
    let agentScratch = AgentScratchStore()
    /// Every agent run. Separate from the reducer on purpose: dictation never waits on
    /// a run, so the hotkey is free the moment one starts.
    let agents: AgentFleet
    /// Rewriting selected text. Its own reducer too, but one at a time with dictation:
    /// both type into the same place.
    let rewrite = RewriteController()
    /// Which app was frontmost when the current utterance began. If an agent has moved
    /// focus by the time the text is ready, typing would land in the agent's window.
    private var captureFrontmostPID: pid_t?
    /// Where the user was when they spoke, for an agent's prompt: "this" and "the
    /// model" mean something in that window, not whichever one an agent finds first.
    private var capturePlace: String?
    /// Shift was pressed during this hold: the words go to an agent, not the model.
    private(set) var agentKeyed = false
    /// The circled region of a question that became a handoff, for the agent to see.
    private var handoffRegion: Data?
    private var lassoFadeTask: Task<Void, Never>?
    /// A circle was drawn for this question and no picture came of it.
    private var circleMissedPicture = false

    var settings: AppSettings
    private var dictionary = PersonalDictionary()

    // In-flight context.
    private var pendingSamples: [Float] = []
    private var currentRaw = ""
    private var currentFinal = ""
    private var currentFormatter: FormatterID = .deterministic
    /// The model's own edit, captured mid-`format` and consumed at `.persist`.
    ///
    /// It has to be taken *there* and not reconstructed later: the dictionary
    /// post-pass and `TextRepair` both run afterwards, and those are this app's
    /// edits, not the model's. Learning from them would teach the dictionary its
    /// own output.
    private var pendingLearning: (heard: String, written: String)?
    private var recordingStartedAt: Date?
    private var currentDuration: TimeInterval = 0

    // Talk state. The thread survives across questions while the answer panel is
    // open, so follow-ups have history; `.endTalkThread` clears it.
    private var talkThread: [TalkTurn] = []
    private(set) var talkContext: TalkContext = .none
    private var contextTask: Task<Void, Never>?
    private var answerTask: Task<Void, Never>?

    /// Built on first use and torn down when the engine changes or speech is switched
    /// off — the Qwen sidecar holds four gigabytes, so it must not outlive the setting.
    private var speech: (any SpeechOutput)?
    private var speechEngine: SpeechEngineID?
    /// Cuts the answer stream into speakable sentences. Non-nil only while a streamed
    /// answer is in flight; an agent summary arrives whole and leaves this alone.
    private var answerSplitter: SpeechText.SentenceSplitter?

    // Cancellable timers / tasks.
    private var minHoldTask: Task<Void, Never>?
    private var lockWindowTask: Task<Void, Never>?
    private var maxDurationTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var workTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var handoffDelayTask: Task<Void, Never>?
    private var voiceStopTask: Task<Void, Never>?

    /// Called after every state change so the UI can react.
    var onStateChange: ((DictationState) -> Void)?

    /// 0→1 progress through the pre-commit grace window, driving the overlay's
    /// "arming" progress bar. Zero outside the provisional window.
    var armingProgress: Double {
        guard case .recording(_, false) = state, let start = recordingStartedAt else { return 0 }
        // A zero grace window commits instantly, so there's no progress to show —
        // and dividing by it would hand the overlay a NaN width.
        guard timings.minHold > 0 else { return 1 }
        return min(1, max(0, Date().timeIntervalSince(start) / timings.minHold))
    }

    /// Rolling history of recent audio levels (oldest → newest) for the scrolling
    /// waveform. Sampled at the overlay's refresh rate via `pushWaveformSample()`.
    private(set) var levelHistory: [Float] = []
    private let waveformBarCount = 32
    private var lastWaveformSampleAt: Date?
    /// Sampling cadence for the waveform, independent of the 60 fps render rate — so
    /// bumping the render rate keeps the same ~2s scroll window (32 bars × ~62 ms).
    private let waveformSampleInterval: TimeInterval = 0.062

    /// Append the current level as one waveform column so the bars scroll left over
    /// time. Throttled to `waveformSampleInterval` even though it's called every
    /// render frame. Cleared whenever we're not recording.
    func pushWaveformSample() {
        guard state.isRecording else {
            if !levelHistory.isEmpty { levelHistory = [] }
            lastWaveformSampleAt = nil
            return
        }
        let now = Date()
        if let last = lastWaveformSampleAt, now.timeIntervalSince(last) < waveformSampleInterval { return }
        lastWaveformSampleAt = now
        var h = levelHistory
        h.append(audioLevel)
        if h.count > waveformBarCount { h.removeFirst(h.count - waveformBarCount) }
        levelHistory = h
    }

    init(engine: any TranscriptionEngine,
         database: AppDatabase,
         hotkeyMonitor: HotkeyMonitor,
         settings: AppSettings) {
        self.engine = engine
        self.database = database
        self.hotkeyMonitor = hotkeyMonitor
        self.settings = settings
        self.agents = AgentFleet(scratch: agentScratch)
        recorder.prewarm()
        agents.settings = { [unowned self] in self.settings }
        agents.speak = { [weak self] text in self?.speakAgentAnswer(text) }
        rewrite.settings = { [unowned self] in self.settings }
        rewrite.vocabulary = { [unowned self] in self.dictionary.vocabularyHints }
        rewrite.onChange = { [weak self] in
            guard let self else { return }
            self.updateHotkeyLicences()
            self.onStateChange?(self.state)
        }
        hotkeyMonitor.setShortcuts(settings.shortcuts)
    }

    // MARK: - External inputs

    func handleHotkey(_ event: HotkeyEvent) {
        switch event {
        case .chordDown:
            switch rewrite.state {
            case .choosing:
                // The menu is open: what is said next is the change, not dictation.
                rewrite.send(.instructionStarted)
                send(.rewriteInstructionStarted)
                // A password field, say, refused the microphone.
                if !state.isRecording { rewrite.send(.instructionAbandoned) }
            case .replacing:
                break
            case .presenting:
                // A finished rewrite is only on the card, so dictating leaves it there.
                send(.optionDown)
            default:
                // Dictation wins over a rewrite in progress. The selected text hasn't
                // been touched, so dropping the rewrite loses nothing.
                rewrite.send(.dismissed)
                send(.optionDown)
            }
        case .chordUp: send(.optionUp)
        case .otherKeyWhileOptionHeld: send(.otherKeyWhileOptionHeld)
        case .escPressed:
            // Esc belongs to dictation, the handoff card and the answer panel. It never
            // stops an agent: those run in the corner, out of the way, and are stopped
            // from there.
            let dictating = state.isRecording || state.isProcessing
            if rewrite.takesEsc && !dictating { rewrite.send(.dismissed) } else { send(.escPressed) }
        case .copyAnswer:
            // The handoff card borrows the panel's keys for esc and ⌘↩ only; ⌘C there
            // would copy a stale answer over the user's clipboard.
            guard state != .processing(.handingOff) else { return }
            if rewriteCardShown {
                SmartInserter.copyToClipboard(rewrite.session.result)
                return
            }
            SmartInserter.copyToClipboard(answerText)
        case let .lassoBegan(point):
            lassoFadeTask?.cancel()
            lassoPoints = [point]
            lassoPhase = .drawing
        case let .lassoMoved(point):
            // Every event would be thousands of points on a long stroke; a point and a
            // half apart is finer than the stroke is wide.
            if let last = lassoPoints.last, hypot(point.x - last.x, point.y - last.y) < 1.5 { return }
            lassoPoints.append(point)
        case .agentKeyPressed:
            if state.isRecording && mode != .rewrite && settings.agentHandoffEnabled { agentKeyed = true }
        case let .lassoEnded(point):
            lassoPoints.append(point)
            finishLasso()
        case .insertAnswer:
            if state == .processing(.handingOff) {
                send(.typeInsteadRequested)
            } else if rewriteCardShown {
                rewrite.send(.insertRequested)
            } else {
                insertAnswerAtCursor()
            }
        case .shortcut(.rewrite):
            requestRewrite(.requested)
        case let .shortcut(.rewriteWith(styleID)):
            requestRewrite(.requestedStyle(styleID))
        case .shortcut(.pasteLast):
            pasteLastDictation()
        case let .rewriteMenu(choice):
            rewrite.send(choice)
        }
    }

    /// Start a rewrite: from a shortcut, or with the text a right-click handed over.
    func requestRewrite(_ event: RewriteSession.Event) {
        switch state {
        case .idle, .notice: break
        // The answer has been read or it hasn't; either way the user has moved on.
        case .answerPresented: send(.escPressed)
        // Mid-dictation both would type into the same place, and a password field has
        // nothing to rewrite.
        case .recording, .awaitingLockTap, .processing, .blockedSecureInput: return
        }
        rewrite.send(event)
    }

    /// Type the newest dictation in History again, for when it landed in the wrong place
    /// or nowhere.
    func pasteLastDictation() {
        guard !state.isRecording, !state.isProcessing, state != .blockedSecureInput,
              let text = (try? database.recentDictations(limit: 1))?.first?.formattedText, !text.isEmpty else {
            NSSound.beep()
            return
        }
        Task { [inserter] in
            await CommandKey.waitForRelease()
            do { try await inserter.insert(text) } catch { SmartInserter.copyToClipboard(text) }
        }
    }

    /// Whether a finished rewrite is on screen. Dictating covers its card, and keys that
    /// act on something hidden would copy or type text the user can't see.
    private var rewriteCardShown: Bool {
        rewrite.state == .presenting && !state.isRecording && !state.isProcessing
    }

    /// Which keys the event tap may take right now. Both reducers have a say, so it is
    /// worked out from both in one place.
    private func updateHotkeyLicences() {
        hotkeyMonitor.setActive(state.isRecording || state.isProcessing)
        // While an answer is up — or the handoff card or a finished rewrite, whose keys
        // are their whole interface — those keys belong to it, not to the app underneath.
        hotkeyMonitor.setAnswerPanelPresented(machine.hasAnswer || state == .processing(.handingOff)
                                              || rewriteCardShown)
        var choosing = false
        if case .choosing = rewrite.state { choosing = true }
        hotkeyMonitor.setRewrite(menuOpen: choosing, busy: rewrite.takesEsc)
    }

    func setSecureInput(_ active: Bool) {
        send(.secureInputChanged(active))
    }

    func updateSettings(_ new: AppSettings) {
        settings = new
        hotkeyMonitor.setShortcuts(new.shortcuts)
    }

    /// Let every key through while Settings is listening for a new shortcut.
    func pauseShortcuts(_ paused: Bool) {
        hotkeyMonitor.setShortcuts(paused ? [] : settings.shortcuts)
    }

    func reloadDictionary() {
        dictionary = (try? database.personalDictionary()) ?? PersonalDictionary()
    }

    // MARK: - Reducer driver

    private func send(_ event: DictationEvent) {
        let effects = machine.handle(event)
        mode = machine.mode
        showsAnswerPanel = machine.hasAnswer
        let newState = machine.state
        if newState != state {
            let wasCommitted = state.isCommitted
            state = newState
            hotkeyMonitor.setLassoArmed(newState.isRecording && settings.lassoEnabled && mode != .rewrite,
                                        handsFree: newState == .recording(.locked, minHoldPassed: true))
            // The circle has done its job once nothing is listening or thinking about it.
            if !newState.isRecording && newState != .processing(.transcribing)
                && newState != .processing(.answering) {
                fadeLasso()
            }
            updateHotkeyLicences()
            updateMediaPlayback(wasCommitted: wasCommitted, isCommitted: newState.isCommitted)
            listenForStopPhrase(newState == .recording(.locked, minHoldPassed: true))
            // Once we leave the active window (idle/notice/blocked), tear down the
            // output-level tap until the next dictation.
            if !newState.isRecording && !newState.isProcessing {
                media.endMonitoring()
            }
            onStateChange?(newState)
        }
        for effect in effects { run(effect) }
        // One card at a time: they share a place on screen and their keys.
        if machine.hasAnswer, rewrite.state == .presenting { rewrite.send(.dismissed) }
        // The spoken change came to nothing: Esc, silence, or a failed transcription.
        if rewrite.state == .listening, !state.isRecording, !state.isProcessing {
            rewrite.send(.instructionAbandoned)
        }
    }

    /// Pause other apps' audio when dictation commits; resume when it ends.
    private func updateMediaPlayback(wasCommitted: Bool, isCommitted: Bool) {
        guard settings.pauseAudioWhileListening else {
            // If the user turned it off mid-session, make sure nothing stays paused.
            media.resumeIfPaused()
            return
        }
        if isCommitted && !wasCommitted {
            media.pauseIfPlaying()
        } else if !isCommitted && wasCommitted {
            media.resumeIfPaused()
        }
    }

    // MARK: - Effect executor

    private func run(_ effect: Effect) {
        switch effect {
        case .startCapture:
            startCapture()
        case .stopCapture:
            stopCapture(discard: false)
        case .stopCaptureDiscard:
            stopCapture(discard: true)
        case .scheduleMinHoldTimer:
            minHoldTask = delay(timings.minHold) { [weak self] in self?.send(.minHoldElapsed) }
        case .scheduleLockWindowTimer:
            lockWindowTask = delay(timings.lockWindow) { [weak self] in self?.send(.lockWindowElapsed) }
        case .cancelLockWindowTimer:
            lockWindowTask?.cancel(); lockWindowTask = nil
        case .transcribe:
            transcribe()
        case let .format(raw):
            // Transcription is done; nothing downstream needs the mic. Resume other
            // apps' audio now rather than making them wait through formatting +
            // insertion. (Idempotent — the leaving-committed resume is a no-op after.)
            media.resumeIfPaused()
            currentRaw = raw
            format(raw)
        case let .formatWithoutModel(raw):
            currentRaw = raw
            format(raw, allowModel: false)
        case .scheduleHandoffDelay:
            handoffStartedAt = Date()
            handoffDelayTask = delay(max(0, settings.agentHandoffDelay)) { [weak self] in
                self?.send(.handoffDelayElapsed)
            }
        case .cancelHandoffDelay:
            handoffDelayTask?.cancel(); handoffDelayTask = nil
        case let .insert(text, viaClipboard):
            currentFinal = text
            insert(text, viaClipboard: viaClipboard)
        case .cancelWork:
            workTask?.cancel(); workTask = nil
        case .rescueToClipboard:
            SmartInserter.copyToClipboard(currentFinal.isEmpty ? currentRaw : currentFinal)
        case .persist:
            persist()
        case .scheduleNoticeDismiss:
            noticeTask = delay(timings.noticeDuration) { [weak self] in self?.send(.noticeExpired) }
        case .passThroughModifier:
            break // we never consumed it
        case .playStartSound:
            if settings.playSounds { NSSound(named: "Tink")?.play() }
        case .playStopSound:
            if settings.playSounds { NSSound(named: "Pop")?.play() }
        case let .answer(question):
            // Deliberately *not* resuming here, unlike `.format`. Asking is a thing you
            // wait through and then read; handing the music back the instant the mic
            // closes means it returns while the model is still thinking, and on a short
            // question the quiet window is brief enough to read as "it never paused".
            // The `.answering` → `.answerPresented` transition resumes it instead, so
            // the window covers the whole ask and still can't outlive it.
            currentRaw = question
            self.question = question
            answer(question)
        case let .runAgent(task):
            // An agent run is many steps long and possibly parked on an approval;
            // holding the pause across all of that would leave the user in silence.
            media.resumeIfPaused()
            // The cap was checked before the handoff was accepted, so this only fails
            // if something else filled the last slot inside the window.
            let region = handoffRegion
            handoffRegion = nil
            if !agents.start(task: task, region: region, place: capturePlace) {
                SmartInserter.copyToClipboard(task)
                Log.agent.error("Agent cap reached inside the handoff window; request copied to the clipboard")
            }
        case let .handOffToClaudeCode(text):
            // Nothing of ours is thinking, so give the music back at the same moment
            // dictation does.
            media.resumeIfPaused()
            currentRaw = text
            handOff(text)
        case let .rewriteInstruction(instruction):
            media.resumeIfPaused()
            rewrite.send(.instructionHeard(dictionary.apply(instruction)))
        case .hideAnswerPanel:
            answerTask?.cancel(); answerTask = nil
            // Taking the panel down ends the run: the step list was the only place the
            // user could see what was happening, so leaving it clicking away behind a
            // closed panel is exactly the thing this feature must never do.
            // Same reasoning for the voice. Esc dismissing the answer and the machine
            // carrying on reading it aloud would leave the user with no way to shut it
            // up short of quitting.
            speech?.stop()
            answerSplitter = nil
            answerText = ""
            streamStarted = false
        case .endTalkThread:
            talkThread = []
            talkHistory = []
            talkContext = .none
            contextTask?.cancel(); contextTask = nil
            circleMissedPicture = false
        }
    }

    // MARK: - Effect implementations

    private func startCapture() {
        cancelTimers()
        pendingSamples = []
        currentRaw = ""; currentFinal = ""
        pendingLearning = nil
        // Pre-fill the waveform buffer so it spans the pill immediately instead of
        // visibly "filling up" like a progress bar.
        levelHistory = Array(repeating: 0, count: waveformBarCount)
        recordingStartedAt = Date()
        captureFrontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        agentKeyed = false
        // A circle from a handoff that was cancelled must not reach the next agent.
        handoffRegion = nil
        // The microphone before anything that asks another app a question: each of those
        // can wait 0.25s on a busy app, and the user is already talking.
        do {
            try recorder.start()
        } catch {
            Log.audio.error("Failed to start capture: \(error.localizedDescription, privacy: .public)")
            send(.transcriptFailed)
            return
        }
        // Pump audio levels into the observable for the waveform.
        let stream = recorder.levels
        levelTask = Task { @MainActor [weak self] in
            for await level in stream {
                self?.audioLevel = level
            }
            self?.audioLevel = 0
        }
        maxDurationTask = delay(timings.maxDuration) { [weak self] in self?.send(.maxDurationReached) }
        capturePlace = AccessibilityContext.frontmostPlace()
        // Warm the formatting model NOW, while the user is still speaking, so the
        // on-device LLM is hot (sub-second) by the time we have a transcript instead
        // of paying its ~5–9s cold start after.
        if mode != .rewrite && settings.formattingEnabled && settings.preferredFormatter == .foundationModel {
            formatter.prewarm()
        }
        AccessibilityContext.prepareFrontmostApp()
        // Same bargain for the voice, and a much longer one to hide: Qwen3-TTS takes
        // ~13s to load. Warming at the start of every recording — not just a Talk one —
        // is deliberate, because the mode isn't decided until the modifier is read, and
        // by then the user is already mid-sentence.
        prewarmSpeech()
        // Start the output-level tap as early as possible. With `minHold` at 0 the
        // pause decision lands on the very next hop, well before the tap's first
        // buffer, so `MediaPlaybackController` waits for a real reading rather than
        // deciding on a cold 0 — this call only gives it a head start. Prompts for
        // the audio-capture permission on first use.
        if settings.pauseAudioWhileListening {
            media.beginMonitoring()
        }
    }

    private func stopCapture(discard: Bool) {
        minHoldTask?.cancel(); maxDurationTask?.cancel()
        let raw = recorder.stop()
        levelTask?.cancel(); audioLevel = 0
        if let start = recordingStartedAt {
            currentDuration = Date().timeIntervalSince(start)
        }
        if discard {
            pendingSamples = []
            return
        }
        // Energy-based VAD: decide speech + trim silence.
        let vad = VoiceActivity.analyze(raw)
        pendingSamples = vad.trimmed
        send(.captureFinished(hasSpeech: vad.hasSpeech))
    }

    /// While a recording is hands-free, check for "okay, stop" each time the user pauses.
    /// Only then: with the keys held down, letting go is the way to stop.
    private func listenForStopPhrase(_ listening: Bool) {
        voiceStopTask?.cancel(); voiceStopTask = nil
        guard listening, settings.voiceStopEnabled else { return }
        voiceStopTask = Task { @MainActor [weak self] in
            var detector = PauseDetector()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !Task.isCancelled else { return }
                let tail = self.recorder.tail(seconds: PauseDetector.window)
                guard detector.justPaused(tail) else { continue }
                let heard = try? await self.engine.transcribe(tail, sampleRate: 16_000).text
                // Cancelled means this recording has already ended some other way.
                guard !Task.isCancelled else { return }
                if self.settings.voiceStopEnabled, let heard, StopPhrase.ends(heard) {
                    self.send(.stopPhraseHeard)
                    return
                }
            }
        }
    }

    private func transcribe() {
        let samples = pendingSamples
        workTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let transcript = try await self.engine.transcribe(samples, sampleRate: 16_000)
                if Task.isCancelled { return }
                self.send(.transcriptReady(transcript.text))
            } catch {
                if Task.isCancelled { return }
                Log.engine.error("Transcription failed: \(error.localizedDescription, privacy: .public)")
                self.send(.transcriptFailed)
            }
        }
    }

    private func format(_ raw: String, allowModel: Bool = true) {
        // Read the text around the cursor so the model can merge cleanly.
        let context = AccessibilityContext.focusedTextContext()
        let style = settings.style(forBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        let snippets = SnippetExpander(settings.snippets)
        var hints = FormattingHints(vocabulary: dictionary.vocabularyHints,
                                    targetBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                    precedingText: context.precedingText,
                                    followingText: context.followingText,
                                    styleDirective: style?.directive)
        // Only the formatting: "agent, …" still reaches an agent from an app set to this.
        let allowFormatter = allowModel && style?.tone != .basicCleanup
        // If the field already contains text, force the model to run (even for tiny
        // utterances that would normally skip it) so the merge/casing is correct.
        let hasSurroundingText = [context.precedingText, context.followingText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .contains { !$0.isEmpty }
        let settings = self.settings
        let dictionary = self.dictionary
        let formatter = self.formatter
        let localServer = self.localServer
        let claudeFormatter = self.claudeFormatter
        let deterministic = self.deterministic

        workTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // 1. Deterministic dictionary pre-pass.
            var text = dictionary.apply(raw)
            var used: FormatterID = .deterministic

            // Asked for an agent outright — Shift during the hold, or "agent, …" — so
            // no model decides. Works with any formatter: the run is the `claude` CLI.
            if allowModel && settings.agentHandoffEnabled,
               let task = self.agentKeyed ? (AgentHandoff.spokenRequest(in: text) ?? text)
                                          : AgentHandoff.spokenRequest(in: text) {
                if Task.isCancelled { return }
                self.currentRaw = task
                if ClaudeCLIFormatter.resolveExecutable(explicitPath: settings.formatterClaudePath) == nil {
                    self.send(.agentUnavailable("Agents need the claude command, so it's on your clipboard"))
                } else if !self.agents.canStart {
                    self.send(.agentUnavailable("Three agents are already running, so it's on your clipboard"))
                } else {
                    self.send(.agentRequested(task))
                }
                return
            }

            // Nothing but a snippet: its text goes in as the user wrote it, untouched by
            // any formatter and with no wait.
            if let snippet = snippets.wholeUtterance(text) {
                self.currentFormatter = .deterministic
                self.send(.formatReady(hasSurroundingText
                    ? TextRepair.joinAtCursor(snippet, precedingText: hints.precedingText, followingText: hints.followingText)
                    : snippet))
                return
            }
            let said = text
            hints.keepPhrases = snippets.triggers(in: said)

            // The Apple on-device model, a local OpenAI-compatible server (LM Studio /
            // Ollama), and Haiku via the `claude` CLI are all "model" formatters that
            // go through the same gate.
            let usesModel = settings.preferredFormatter == .foundationModel
                || settings.preferredFormatter == .localServer
                || settings.preferredFormatter == .claude

            if allowFormatter
                && settings.formattingEnabled
                && usesModel
                && PromptBuilder.shouldUseModel(for: text, hasSurroundingText: hasSurroundingText,
                                                hasStyle: hints.styleDirective != nil)
                && text.count <= PromptBuilder.maxCharsForModel {
                do {
                    let result: FormattedResult
                    if settings.preferredFormatter == .localServer {
                        let config = LocalServerFormatter.Config(endpoint: settings.localServerURL,
                                                                 model: settings.localServerModel)
                        result = try await localServer.format(text, hints: hints, config: config)
                    } else if settings.preferredFormatter == .claude,
                              let apiKey = AnthropicAPIFormatter.apiKey() {
                        // The model decides everywhere except mid-text: continuing a
                        // note that ends "Can you", Haiku still handed off "turn off the
                        // living room lights…". In an empty chat composer it is unreliable
                        // (12 of 16 wrong, measured) — which is what Shift and "agent, …"
                        // are for; the user chose to keep the model's guess alongside them.
                        // Without the `claude` binary a handoff would lose the words to a
                        // run that fails at launch.
                        let offerHandoff = settings.agentHandoffEnabled
                            && !hasSurroundingText
                            // A style sends short text to the model. It must not also
                            // send short commands to an agent.
                            && PromptBuilder.shouldUseModel(for: text)
                            && ClaudeCLIFormatter.resolveExecutable(explicitPath: settings.formatterClaudePath) != nil
                        let reply = try await AnthropicAPIFormatter().format(
                            text, hints: hints, model: settings.formatterClaudeModel, apiKey: apiKey,
                            offerHandoff: offerHandoff)
                        switch reply {
                        case let .text(formatted):
                            result = formatted
                        case .agentHandoff:
                            // The user's words after the dictionary pass, untouched by the
                            // model — that is what the agent is given. Nothing is learned:
                            // there is no "written" half to compare against.
                            if Task.isCancelled { return }
                            if self.agents.canStart {
                                self.send(.agentRequested(text))
                            } else {
                                self.currentRaw = text
                                self.send(.agentUnavailable("Three agents are already running, so it's on your clipboard"))
                            }
                            return
                        }
                    } else if settings.preferredFormatter == .claude {
                        let config = ClaudeCLIFormatter.Config(
                            model: settings.formatterClaudeModel,
                            executablePath: settings.formatterClaudePath)
                        result = try await claudeFormatter.format(text, hints: hints, config: config)
                    } else {
                        result = try await formatter.format(text, hints: hints)
                    }
                    // Snapshot the pair before anything else touches it. `text` here
                    // is still exactly what the model was handed.
                    if settings.dictionaryLearningEnabled {
                        self.pendingLearning = (heard: text, written: result.text)
                    }
                    text = result.text
                    used = result.formatter
                } catch {
                    text = DeterministicCleanup.clean(text)
                    used = .deterministic
                }
            } else if settings.formattingEnabled {
                let result = (try? await deterministic.format(text, hints: hints))
                text = result?.text ?? DeterministicCleanup.clean(text)
                used = .deterministic
            }

            // The model reworded a snippet's phrase, so its text would never appear. The
            // plain version keeps the phrase.
            if !snippets.survived(from: said, in: text) {
                text = DeterministicCleanup.clean(said)
                used = .deterministic
                // Learning the rewording would teach the dictionary to break the phrase.
                self.pendingLearning = nil
            }

            // 2. Dictionary post-pass (the model may re-break replaced terms).
            text = dictionary.apply(text)
            // 3. Safety net: collapse accidental doubled words the model missed.
            text = TextRepair.removeAccidentalDuplicates(text)
            // 4. Casing against the text before the cursor, then snippets, then spacing at
            // the insertion point. Snippets go in after everything that edits words.
            if hasSurroundingText {
                // The field is readable and already has text: on the deterministic/
                // short path the model never saw the context, so fix casing here
                // (mid-sentence continuations shouldn't capitalize), then compute the
                // exact leading seam — one space, or none before punctuation.
                if settings.formattingEnabled && used == .deterministic {
                    text = TextRepair.lowercaseContinuationIfMidSentence(text, precedingText: hints.precedingText,
                                                                         keeping: hints.vocabulary)
                }
                text = TextRepair.joinAtCursor(snippets.expand(text), precedingText: hints.precedingText,
                                                followingText: hints.followingText)
            } else {
                // Can't see the field (empty, or an Electron/web app like Claude
                // Desktop that hides its text): append a trailing space so back-to-
                // back dictations stay separated.
                text = TextRepair.appendSeparatorSpace(snippets.expand(text))
            }
            if Task.isCancelled { return }
            self.currentFormatter = used
            self.send(.formatReady(text))
        }
    }

    private func insert(_ text: String, viaClipboard: Bool) {
        // An agent moved focus while the user was speaking: the frontmost app is now
        // whatever the agent opened, and typing would put the user's words in it.
        if !viaClipboard, agents.drivesScreen,
           let before = captureFrontmostPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != before {
            send(.insertRerouted)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if viaClipboard {
                    SmartInserter.copyToClipboard(text)
                } else {
                    try await self.inserter.insert(text)
                }
                self.send(.insertFinished)
            } catch {
                Log.insert.error("Insert failed: \(error.localizedDescription, privacy: .public)")
                self.send(.insertFailed)
            }
        }
    }

    // MARK: - Claude Code handoff

    /// Clean the transcript and type it into the Claude Code session.
    ///
    /// The model formatter is deliberately skipped. The destination is a coding agent
    /// that reads intent, not a document that has to read well, and the formatter now
    /// costs 6–10s (`ClaudeCLIFormatter`) — a wait the user would pay on the way to a
    /// wait. What does run is the personal dictionary, which is the part that matters
    /// here: it's what turns "gee are dee bee" into `GRDB` before an agent goes
    /// looking for the wrong file.
    ///
    /// Failure is a notice, never a fallback. Quietly rerouting the utterance to a
    /// model because no session was found would hand words meant for a terminal to
    /// something the user didn't pick.
    private func handOff(_ raw: String) {
        let text = DeterministicCleanup.clean(dictionary.apply(raw))
        let submit = settings.claudeCodeSubmitOnPaste
        let bundleID = settings.claudeCodeAppBundleID
        let handoff = self.handoff

        workTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.currentFinal = text
                try await handoff.send(text, submit: submit, bundleID: bundleID)
                if Task.isCancelled { return }
                self.currentFormatter = .deterministic
                self.send(.insertFinished)
            } catch {
                if Task.isCancelled { return }
                let reason = error.localizedDescription
                Log.insert.error("Claude Code handoff failed: \(reason, privacy: .public)")
                // The text is rescued to the clipboard either way, which is the right
                // consolation prize: the words survive and one ⌘V puts them where they
                // were going.
                self.send(.handoffFailed(reason))
            }
        }
    }

    // MARK: - Talk

    // MARK: - Circle to ask

    /// A stroke ended. Big enough to be a circle, it makes this utterance a question
    /// about the region, and the region is captured now — while the user is still
    /// speaking — so the picture is ready by the time the words are.
    private func finishLasso() {
        guard let region = Lasso.region(for: lassoPoints), state.isRecording else {
            lassoPoints = []
            lassoPhase = .none
            return
        }
        lassoPhase = .settled
        send(.regionSelected)

        let appName = NSWorkspace.shared.frontmostApplication?.localizedName
        let selected = AccessibilityContext.selectedText()
        contextTask?.cancel()
        contextTask = Task { @MainActor [weak self] in
            let jpeg = PermissionsService.screenRecordingGranted ? await ScreenCapture.captureRegion(region) : nil
            guard let self, !Task.isCancelled else { return }
            self.circleMissedPicture = jpeg == nil
            self.talkContext = TalkContext(selectedText: selected,
                                           frontmostAppName: appName,
                                           screenshotJPEG: jpeg,
                                           isCircledRegion: jpeg != nil)
        }
    }

    private func fadeLasso() {
        guard lassoPhase == .drawing || lassoPhase == .settled else { return }
        lassoPhase = .fading
        lassoFadeTask?.cancel()
        lassoFadeTask = delay(0.6) { [weak self] in
            self?.lassoPoints = []
            self?.lassoPhase = .none
        }
    }

    private func answer(_ question: String) {
        // `answerText` is deliberately left alone — a follow-up keeps the previous
        // answer visible until its own first token arrives.
        streamStarted = false
        // Fresh splitter per answer, and stop whatever the last one was still saying.
        speech?.stop()
        answerSplitter = settings.speechEnabled
            ? SpeechText.SentenceSplitter(limit: settings.speechMaxCharacters)
            : nil
        talkHistory = talkThread
        // If the screenshot is still being captured, wait for it — but never let a
        // stuck capture hold the answer hostage.
        let pendingContext = contextTask
        let settings = self.settings
        let credentials = self.credentials
        let localTalk = self.localTalk

        answerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await pendingContext?.value
            if Task.isCancelled { return }

            // Only now: the capture task is what puts the circled text in the context.
            let context = self.talkContext
            let thread = TalkPromptBuilder.thread(priorTurns: self.talkThread,
                                                  question: question,
                                                  context: context)

            // The user circled something and there's no picture of it. Answering
            // anyway gets "I can't see anything" at best and a confident guess at
            // worst; neither is what they asked.
            if self.circleMissedPicture {
                self.circleMissedPicture = false
                SmartInserter.copyToClipboard(question)
                if PermissionsService.screenRecordingGranted {
                    self.send(.answerFailed("Couldn't capture what you circled. Your question is on the clipboard"))
                } else {
                    PermissionsService.requestScreenRecording()
                    self.send(.answerFailed("Circling needs Screen Recording. Turn it on in System Settings, then reopen the app. Your question is on the clipboard"))
                }
                return
            }

            // When dictation is formatted by Claude over the API, the same model and
            // key answer the question, and may hand it to an agent instead. Any other
            // formatter means the user picked a Talk provider and gets that.
            if settings.preferredFormatter == .claude, let apiKey = AnthropicAPIFormatter.apiKey() {
                let offerHandoff = settings.agentHandoffEnabled
                    && ClaudeCLIFormatter.resolveExecutable(explicitPath: settings.formatterClaudePath) != nil
                let request = TalkRequest(thread: thread, context: context,
                                          systemPrompt: TalkPromptBuilder.systemPrompt(for: context, offerHandoff: offerHandoff))
                do {
                    let reply = try await AnthropicTalkProvider().answer(
                        request, model: settings.formatterClaudeModel, apiKey: apiKey,
                        offerHandoff: offerHandoff,
                        onDelta: { [weak self] delta in Task { @MainActor in self?.appendAnswerDelta(delta) } })
                    if Task.isCancelled { return }
                    switch reply {
                    case let .answer(full):
                        self.talkThread = thread + [TalkTurn(role: .assistant, text: full)]
                        self.answerText = full
                        self.send(.answerReady)
                        self.speakAnswer(full)
                    case .agentHandoff:
                        if self.agents.canStart {
                            self.handoffRegion = context.isCircledRegion ? context.screenshotJPEG : nil
                            self.send(.agentRequested(question))
                        } else {
                            self.send(.agentUnavailable("Three agents are already running, so it's on your clipboard"))
                        }
                    }
                } catch {
                    if Task.isCancelled { return }
                    let reason = Self.describe(error)
                    Log.talk.error("Talk failed: \(reason, privacy: .public)")
                    self.send(.answerFailed(reason))
                }
                return
            }

            let request = TalkRequest(thread: thread,
                                      context: context,
                                      systemPrompt: TalkPromptBuilder.systemPrompt(for: context))
            let config = settings.talkConfig

            do {
                let full = try await self.runProvider(request, config: config,
                                                      credentials: credentials,
                                                      local: localTalk)
                if Task.isCancelled { return }
                self.talkThread = thread + [TalkTurn(role: .assistant, text: full)]
                self.answerText = full
                self.send(.answerReady)
                self.speakAnswer(full)
            } catch {
                if Task.isCancelled { return }
                let reason = Self.describe(error)
                Log.talk.error("Talk failed: \(reason, privacy: .public)")
                self.send(.answerFailed(reason))
            }
        }
    }

    // MARK: - Speech

    /// Read an answer out loud, if the user asked for that.
    ///
    /// Answers only. Three paths deliberately never reach here:
    ///
    /// * **Dictation.** The text is going into the user's document as they watch. Saying
    ///   it back is noise, and this is the one path where latency is the whole product.
    /// * **The Claude Code handoff.** ⌃⌥ with `claudeCodeHandoffEnabled` types into a
    ///   terminal; there is no answer, only a prompt the user is about to watch run.
    /// * **`ClaudeCLIFormatter`.** It drives `claude -p` non-interactively as part of
    ///   formatting, and its output is dictation — see above. Nothing on that path calls
    ///   this, and the gate below means that even if something did, it would stay silent
    ///   unless the user had explicitly switched speech on.
    private func speakAnswer(_ text: String) {
        let config = settings.speechConfig
        guard config.enabled else { return }

        // A streamed answer has already been spoken sentence by sentence; all that is
        // left is whatever came after the last sentence break. Re-speaking the whole
        // thing here is the obvious bug this guards against — it would read the answer
        // twice, the second time over the top of the first.
        if var splitter = answerSplitter {
            let tail = splitter.finish()
            answerSplitter = nil
            if let tail, let output = speechOutput(for: config) {
                output.enqueue(tail, config: config)
            }
            return
        }

        // Not streamed — an agent summary arrives whole.
        guard let spoken = SpeechText.spoken(from: text, limit: config.maxCharacters) else {
            return
        }
        speechOutput(for: config)?.speak(spoken, config: config)
    }

    /// An agent's final answer arrives whole, and may land while a Talk answer is
    /// streaming — so it never touches that answer's sentence splitter.
    private func speakAgentAnswer(_ text: String) {
        let config = settings.speechConfig
        guard config.enabled,
              let spoken = SpeechText.spoken(from: text, limit: config.maxCharacters) else { return }
        speechOutput(for: config)?.speak(spoken, config: config)
    }

    /// Speak a fixed line, for the Test voice button in Settings. Ignores
    /// `speechEnabled` on purpose: the user pressed a button that says "test", and
    /// making them switch the feature on first to hear whether it works is backwards.
    func speakSample() {
        var config = settings.speechConfig
        config.enabled = true
        speechOutput(for: config)?.speak(
            "Gaithano Speak is ready. This is how answers will sound.", config: config)
    }

    /// Start the engine loading before there is anything to say.
    ///
    /// Qwen takes ~13s to become usable, so doing this lazily would mean the first
    /// answer of every session is read out long after the user has finished reading it
    /// themselves. Called when a Talk or agent utterance *starts*, which is the same
    /// bargain `formatter.prewarm()` makes on the dictation path.
    private func prewarmSpeech() {
        let config = settings.speechConfig
        guard config.enabled else { return }
        speechOutput(for: config)?.prewarm(config: config)
    }

    /// Build the synthesiser, replacing it if the engine changed. Switching away from
    /// Qwen shuts its sidecar down rather than leaving the weights resident.
    private func speechOutput(for config: SpeechConfig) -> (any SpeechOutput)? {
        if let speech, speechEngine == config.engine { return speech }
        (speech as? QwenSpeechOutput)?.shutdown()
        let created: any SpeechOutput
        switch config.engine {
        case .system: created = SystemSpeechOutput()
        case .qwen3: created = QwenSpeechOutput()
        }
        speech = created
        speechEngine = config.engine
        return created
    }

    /// Idempotent, and safe to call when nothing is running — every panel-dismissal
    /// path goes through it.


    /// Run the configured provider, falling back to the local server when a cloud
    /// provider is unusable — an unconfigured or offline Vertex shouldn't mean no
    /// answer at all, and the local path keeps everything on the machine.
    private func runProvider(_ request: TalkRequest,
                             config: TalkConfig,
                             credentials: GoogleCredentials,
                             local: LocalServerTalkProvider) async throws -> String {
        let onDelta: @Sendable (String) -> Void = { [weak self] delta in
            Task { @MainActor in self?.appendAnswerDelta(delta) }
        }

        let cloud: TalkProvider
        switch config.provider {
        case .localServer:
            return try await local.answer(request, config: config, onDelta: onDelta)
        case .vertexGemini:
            cloud = VertexTalkProvider(credentials: credentials)
        case .claudeCode:
            cloud = ClaudeCodeTalkProvider()
        }

        do {
            return try await cloud.answer(request, config: config, onDelta: onDelta)
        } catch let error as TalkError where error.isFallbackWorthy {
            Log.talk.notice("\(config.provider.rawValue, privacy: .public) unusable (\(Self.describe(error), privacy: .public)); falling back to the local server")
            // Drop anything the failed attempt streamed so the two don't concatenate.
            streamStarted = false
            var localConfig = config
            localConfig.provider = .localServer
            localConfig.model = settings.localServerModel
            localConfig.endpoint = settings.localServerURL
            return try await local.answer(request, config: localConfig, onDelta: onDelta)
        }
    }

    /// Only surface deltas while this answer is still the live one; late callbacks
    /// from a cancelled request are dropped.
    private func appendAnswerDelta(_ delta: String) {
        guard case .processing(.answering) = state else { return }
        // The first token of a new answer replaces the old one; everything after
        // appends to it.
        if !streamStarted { answerText = ""; streamStarted = true; fadeLasso() }
        answerText += delta
        speakStreamingDelta(delta)
    }

    /// Feed the stream to the voice a sentence at a time.
    ///
    /// Qwen synthesises at about 1× realtime, so speaking only on `.answerReady` means
    /// the user waits for the whole answer to arrive and then waits again for it to be
    /// read. Splitting on sentences overlaps the two, and turns the wait into the
    /// length of the first sentence.
    private func speakStreamingDelta(_ delta: String) {
        let config = settings.speechConfig
        guard config.enabled, var splitter = answerSplitter else { return }
        defer { answerSplitter = splitter }
        guard let output = speechOutput(for: config) else { return }
        for sentence in splitter.accept(delta) {
            output.enqueue(sentence, config: config)
        }
    }

    /// Dismiss the panel and insert the answer at the cursor (⌘⏎).
    private func insertAnswerAtCursor() {
        let text = answerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // Dismissed before the paste, not after: a paste takes a quarter of a second, and
        // an Esc sent at the end of it would cancel a recording started meanwhile.
        send(.escPressed)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.inserter.insert(text)
            } catch {
                Log.insert.error("Answer insert failed: \(error.localizedDescription, privacy: .public)")
                SmartInserter.copyToClipboard(text)
            }
        }
    }

    private static func describe(_ error: Error) -> String {
        guard let talk = error as? TalkError else { return error.localizedDescription }
        switch talk {
        case let .notConfigured(reason): return reason
        case let .unreachable(reason): return "Can't reach the model: \(reason)"
        case let .http(code, message):
            return message.isEmpty ? "Model returned HTTP \(code)" : message
        case .emptyResponse: return "The model returned nothing"
        case .timedOut: return "The model timed out"
        case let .underlying(reason): return reason
        }
    }

    private func persist() {
        let record = DictationRecord(
            createdAt: Date(),
            rawText: currentRaw,
            formattedText: currentFinal,
            durationSec: currentDuration,
            wordCount: DictationStats.wordCount(currentFinal),
            engineID: engine.id.rawValue,
            formatterID: currentFormatter.rawValue
        )
        do { try database.save(record) }
        catch { Log.coordinator.error("Persist failed: \(error.localizedDescription, privacy: .public)") }

        learnFromLastFormat()
    }

    /// Turn the model's corrections into dictionary candidates.
    ///
    /// Deliberately after insertion: the text is already on screen, so the diff, the
    /// write, and the dictionary reload all happen on time the user isn't waiting on.
    private func learnFromLastFormat() {
        guard settings.dictionaryLearningEnabled, let pair = pendingLearning else { return }
        pendingLearning = nil

        let observations = DictionaryLearner.observe(heard: pair.heard, written: pair.written)
        guard !observations.isEmpty else { return }

        let database = self.database
        let policy = settings.learningPolicy
        Task { @MainActor [weak self] in
            let outcome = await Task.detached(priority: .utility) { () -> LearningOutcome? in
                try? database.learn(from: observations, policy: policy)
            }.value

            guard let self, let outcome, !outcome.isEmpty else { return }
            for entry in outcome.accepted {
                Log.coordinator.info("Learned \(entry.phrase, privacy: .private) → \(entry.replacement, privacy: .private)")
            }
            // A newly promoted entry has to be live for the *next* dictation, so
            // reload here rather than waiting for someone to open Settings.
            if !outcome.accepted.isEmpty { self.reloadDictionary() }
            self.onLearningChanged?(outcome)
        }
    }

    /// Set by `AppEnvironment` so Settings can show what was learned or is waiting.
    var onLearningChanged: ((LearningOutcome) -> Void)?

    // MARK: - Helpers

    private func cancelTimers() {
        minHoldTask?.cancel(); lockWindowTask?.cancel()
        maxDurationTask?.cancel(); noticeTask?.cancel()
    }

    private func delay(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if Task.isCancelled { return }
            action()
        }
    }
}

#if DEBUG
// MARK: - Render harness

extension RecordingCoordinator {
    /// Pose the coordinator for `UIRenderHarness`, which draws every overlay state to a
    /// PNG without a microphone, a model, or a keypress. Debug builds only.
    func debugPose(state: DictationState,
                   showsAnswerPanel: Bool = false,
                   answer: String = "",
                   question: String = "",
                   history: [TalkTurn] = [],
                   levels: [Float] = [],
                   lassoPhase: LassoPhase = .none,
                   handoff: String? = nil) {
        self.state = state
        self.showsAnswerPanel = showsAnswerPanel
        self.answerText = answer
        self.question = question
        self.talkHistory = history
        self.levelHistory = levels
        self.lassoPhase = lassoPhase
        if let handoff {
            var m = DictationStateMachine()
            m.handle(.optionDown); m.handle(.minHoldElapsed); m.handle(.optionUp)
            m.handle(.captureFinished(hasSpeech: true)); m.handle(.transcriptReady(handoff))
            m.handle(.agentRequested(handoff))
            machine = m
            handoffStartedAt = Date().addingTimeInterval(-0.6)
        }
    }
}
#endif
