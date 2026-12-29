import Testing
@testable import SpeakCore

@Suite("Dictation state machine")
struct DictationStateMachineTests {

    // MARK: - Hold-to-talk happy path

    @Test("Clean hold-and-release runs the full pipeline")
    func holdRelease() {
        var m = DictationStateMachine()

        var effects = m.handle(.optionDown)
        #expect(m.state == .recording(.hold, minHoldPassed: false))
        #expect(effects.contains(.startCapture))
        #expect(effects.contains(.scheduleMinHoldTimer))

        effects = m.handle(.minHoldElapsed)
        #expect(m.state == .recording(.hold, minHoldPassed: true))

        effects = m.handle(.optionUp)
        #expect(m.state == .processing(.transcribing))
        #expect(effects.contains(.stopCapture))

        effects = m.handle(.captureFinished(hasSpeech: true))
        #expect(effects == [.transcribe])
        #expect(m.state == .processing(.transcribing))

        effects = m.handle(.transcriptReady("hello world this is a test"))
        #expect(m.state == .processing(.formatting))
        // `.endTalkThread` rides along on every dictate-mode transcript: it is how a
        // Talk thread gets dropped when the user's next utterance is plain dictation.
        #expect(effects == [.format("hello world this is a test"), .endTalkThread])

        effects = m.handle(.formatReady("Hello world, this is a test."))
        #expect(m.state == .processing(.inserting))
        #expect(effects == [.insert("Hello world, this is a test.", viaClipboard: false)])

        effects = m.handle(.insertFinished)
        #expect(m.state == .idle)
        #expect(effects == [.persist])
    }

    // MARK: - Double-tap hands-free lock

    @Test("Quick tap then press locks hands-free")
    func doubleTapLocks() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        // Release before minHold → awaiting the second tap.
        let up = m.handle(.optionUp)
        #expect(m.state == .awaitingLockTap)
        #expect(up == [.scheduleLockWindowTimer])

        let down = m.handle(.optionDown)
        #expect(m.state == .recording(.locked, minHoldPassed: true))
        #expect(down.contains(.cancelLockWindowTimer))
        #expect(down.contains(.playStartSound)) // lock is a commit point

        // A subsequent press stops locked recording.
        let stop = m.handle(.optionDown)
        #expect(m.state == .processing(.transcribing))
        #expect(stop.contains(.stopCapture))
    }

    @Test("Lone quick tap with no second press transcribes what it has")
    func loneTapTranscribes() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        m.handle(.optionUp)
        let elapsed = m.handle(.lockWindowElapsed)
        #expect(m.state == .processing(.transcribing))
        #expect(elapsed == [.stopCapture])
    }

    @Test("Esc stops a locked hands-free session")
    func escStopsLocked() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        m.handle(.optionUp)
        m.handle(.optionDown) // locked
        let esc = m.handle(.escPressed)
        #expect(m.state == .idle)
        #expect(esc == [.stopCaptureDiscard])
    }

    // MARK: - Option-as-modifier passthrough (the critical rule)

    @Test("A key pressed within the grace window silently cancels and passes through")
    func optionModifierPassthrough() {
        var m = DictationStateMachine()
        let down = m.handle(.optionDown)
        // No sound/overlay yet — provisional and silent.
        #expect(!down.contains(.playStartSound))
        let other = m.handle(.otherKeyWhileOptionHeld)
        #expect(m.state == .idle)
        #expect(other.contains(.passThroughModifier))
        #expect(other.contains(.stopCaptureDiscard))
        #expect(!other.contains(.playStopSound)) // silent — nothing "happened"
    }

    @Test("After the grace window commits, stray keys are ignored (don't kill dictation)")
    func modifierAfterCommitIgnored() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        let commit = m.handle(.minHoldElapsed)
        #expect(commit.contains(.playStartSound)) // feedback happens at commit
        #expect(m.state == .recording(.hold, minHoldPassed: true))
        let other = m.handle(.otherKeyWhileOptionHeld)
        #expect(other.isEmpty)
        #expect(m.state == .recording(.hold, minHoldPassed: true)) // still recording
    }

    @Test("Overlay and commit state track the grace window")
    func overlayGating() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        #expect(m.state.showsOverlay == true)   // provisional: shows the arming bar
        #expect(m.state.isArming == true)
        #expect(m.state.isCommitted == false)
        m.handle(.minHoldElapsed)
        #expect(m.state.showsOverlay == true)   // committed: waveform
        #expect(m.state.isArming == false)
        #expect(m.state.isCommitted == true)
    }

    // MARK: - Cancel & escape

    @Test("Esc cancels an active hold")
    func escCancelsHold() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        m.handle(.minHoldElapsed)
        let esc = m.handle(.escPressed)
        #expect(m.state == .idle)
        #expect(esc == [.stopCaptureDiscard])
    }

    @Test("Esc cancels in-flight processing")
    func escCancelsProcessing() {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.minHoldElapsed); m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        m.handle(.transcriptReady("some words here to format"))
        #expect(m.state == .processing(.formatting))
        let esc = m.handle(.escPressed)
        #expect(m.state == .idle)
        #expect(esc == [.cancelWork])
    }

    // MARK: - No speech

    @Test("VAD-empty capture shows a no-speech notice")
    func noSpeechFromVAD() {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.minHoldElapsed); m.handle(.optionUp)
        let fin = m.handle(.captureFinished(hasSpeech: false))
        #expect(m.state == .notice(.noSpeech))
        #expect(fin == [.scheduleNoticeDismiss])
        m.handle(.noticeExpired)
        #expect(m.state == .idle)
    }

    @Test("Blank transcript shows a no-speech notice")
    func blankTranscript() {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.minHoldElapsed); m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        m.handle(.transcriptReady("   \n  "))
        #expect(m.state == .notice(.noSpeech))
    }

    // MARK: - Max duration

    @Test("Max duration auto-stops and transcribes")
    func maxDuration() {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.minHoldElapsed)
        let cut = m.handle(.maxDurationReached)
        #expect(m.state == .processing(.transcribing))
        #expect(cut.contains(.stopCapture))
    }

    // MARK: - Secure input

    @Test("Secure input at idle disarms, clearing re-arms")
    func secureInputIdle() {
        var m = DictationStateMachine()
        m.handle(.secureInputChanged(true))
        #expect(m.state == .blockedSecureInput)
        // Hotkey does nothing while blocked.
        let down = m.handle(.optionDown)
        #expect(m.state == .blockedSecureInput)
        #expect(down.isEmpty)
        m.handle(.secureInputChanged(false))
        #expect(m.state == .idle)
    }

    @Test("Secure input during recording reroutes insertion to the clipboard")
    func secureInputRoutesToClipboard() {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.minHoldElapsed)
        m.handle(.secureInputChanged(true))
        #expect(m.state == .recording(.hold, minHoldPassed: true)) // still recording
        m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        m.handle(.transcriptReady("secret words go here now"))
        let ins = m.handle(.formatReady("Secret words go here now."))
        #expect(ins == [.insert("Secret words go here now.", viaClipboard: true)])
    }

    // MARK: - Insert failure rescue

    @Test("Insert failure copies to clipboard and notifies")
    func insertFailureRescue() {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.minHoldElapsed); m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        m.handle(.transcriptReady("words that will fail to insert"))
        m.handle(.formatReady("Words that will fail to insert."))
        let fail = m.handle(.insertFailed)
        #expect(fail.contains(.rescueToClipboard))
        if case .notice(.error) = m.state {} else {
            Issue.record("expected an error notice, got \(m.state)")
        }
    }

    // MARK: - Transcription failure

    @Test("Transcription failure surfaces an error notice")
    func transcriptionFailure() {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.minHoldElapsed); m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        let fail = m.handle(.transcriptFailed)
        #expect(fail == [.scheduleNoticeDismiss, .endTalkThread])
        if case .notice(.error) = m.state {} else {
            Issue.record("expected an error notice, got \(m.state)")
        }
    }

    /// The coordinator reports a microphone that won't open while still inside
    /// `.startCapture`, so the min-hold timer is scheduled after the failure.
    @Test("A microphone that won't start is an error, not a live recording")
    func captureFailure() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        let fail = m.handle(.transcriptFailed)
        #expect(fail.contains(.stopCaptureDiscard))
        #expect(fail.contains(.scheduleNoticeDismiss))
        guard case .notice(.error) = m.state else {
            Issue.record("expected an error notice, got \(m.state)")
            return
        }
        // The late timer and the release must not bring a recording back.
        #expect(m.handle(.minHoldElapsed).isEmpty)
        #expect(m.handle(.optionUp).isEmpty)
        m.handle(.noticeExpired)
        #expect(m.state == .idle)
    }

    // MARK: - Nothing typed or spoken goes missing

    /// Drive a dictation to the point where its text is being typed.
    private func inserting(secure: Bool = false) -> DictationStateMachine {
        var m = DictationStateMachine()
        runToTranscript(&m, text: "hello world this is a test")
        if secure { m.handle(.secureInputChanged(true)) }
        m.handle(.formatReady("Hello world, this is a test."))
        return m
    }

    @Test("A dictation that couldn't be typed is still in history")
    func failedInsertIsSaved() {
        var m = inserting()
        #expect(m.handle(.insertFailed).contains(.persist))
    }

    /// By now the paste has been sent, so there is nothing left to cancel; giving up on
    /// it only lost the history entry for text the user can see.
    @Test("Esc while the text is being typed doesn't lose the history entry")
    func escWhileInserting() {
        var m = inserting()
        #expect(m.handle(.escPressed).isEmpty)
        #expect(m.handle(.insertFinished) == [.persist])
        #expect(m.state == .idle)
    }

    @Test("Text sent to the clipboard because of a password field says so")
    func secureRerouteIsAnnounced() {
        var m = inserting(secure: true)
        let done = m.handle(.insertFinished)
        #expect(done.contains(.persist))
        #expect(done.contains(.scheduleNoticeDismiss))
        guard case .notice(.copiedToClipboard) = m.state else {
            Issue.record("expected a clipboard notice, got \(m.state)")
            return
        }
        m.handle(.noticeExpired)
        #expect(m.state == .blockedSecureInput)
    }

    /// The watcher only reports changes, so a machine that went to `.idle` with secure
    /// input on stayed armed until the password field lost focus.
    @Test("Every way out of a dictation respects secure input")
    func exitsRespectSecureInput() {
        var held = DictationStateMachine()
        held.handle(.optionDown); held.handle(.minHoldElapsed)
        held.handle(.secureInputChanged(true))
        held.handle(.escPressed)
        #expect(held.state == .blockedSecureInput)

        var combo = DictationStateMachine()
        combo.handle(.optionDown)
        combo.handle(.secureInputChanged(true))
        combo.handle(.otherKeyWhileOptionHeld)
        #expect(combo.state == .blockedSecureInput)

        var tapped = DictationStateMachine()
        tapped.handle(.optionDown); tapped.handle(.optionUp)
        tapped.handle(.secureInputChanged(true))
        tapped.handle(.escPressed)
        #expect(tapped.state == .blockedSecureInput)

        var formatting = DictationStateMachine()
        runToTranscript(&formatting, text: "hello world this is a test")
        formatting.handle(.secureInputChanged(true))
        formatting.handle(.escPressed)
        #expect(formatting.state == .blockedSecureInput)
    }

    // MARK: - Notice → restart

    @Test("Starting a new dictation from a notice restarts capture")
    func restartFromNotice() {
        var m = DictationStateMachine(state: .notice(.noSpeech))
        let down = m.handle(.optionDown)
        #expect(m.state == .recording(.hold, minHoldPassed: false))
        #expect(down.contains(.startCapture))
    }

    // MARK: - Agent handoff

    /// Drive a press through to a transcript, returning the effects that transcript
    /// produced.
    @discardableResult
    private func runToTranscript(_ m: inout DictationStateMachine, text: String) -> [Effect] {
        m.handle(.optionDown)
        m.handle(.minHoldElapsed)
        m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        return m.handle(.transcriptReady(text))
    }

    private let task = "restart checkout service on staging and tell me if latency drops"

    @Test("A handoff from formatting waits out the window, then runs the transcript")
    func handoffFromDictation() {
        var m = DictationStateMachine()
        runToTranscript(&m, text: task)
        #expect(m.state == .processing(.formatting))

        let requested = m.handle(.agentRequested(task))
        #expect(m.state == .processing(.handingOff))
        #expect(requested == [.endTalkThread, .scheduleHandoffDelay])
        #expect(m.handoffTask == task)

        let elapsed = m.handle(.handoffDelayElapsed)
        #expect(elapsed == [.runAgent(task)])
        // The run lives outside the reducer: dictation is free the moment it starts.
        #expect(m.state == .idle)
        #expect(m.handoffTask == nil)
    }

    @Test("Esc during the window cancels the run before it starts")
    func escCancelsHandoff() {
        var m = DictationStateMachine()
        runToTranscript(&m, text: task)
        m.handle(.agentRequested(task))

        #expect(m.handle(.escPressed) == [.cancelHandoffDelay])
        #expect(m.state == .idle)
        // A late timer must not resurrect it.
        #expect(m.handle(.handoffDelayElapsed).isEmpty)
    }

    @Test("⌘↩ during the window types the words instead")
    func typeInstead() {
        var m = DictationStateMachine()
        runToTranscript(&m, text: task)
        m.handle(.agentRequested(task))

        #expect(m.handle(.typeInsteadRequested) == [.cancelHandoffDelay, .formatWithoutModel(task)])
        #expect(m.state == .processing(.formatting))
        #expect(m.handle(.formatReady("Restart.")) == [.insert("Restart.", viaClipboard: false)])
        #expect(m.handle(.insertFinished) == [.persist])
        #expect(m.handle(.handoffDelayElapsed).isEmpty)
    }

    /// Parakeet answers a second of room tone with its best short guess. Typing
    /// "Thank you." is fine; handing it to something that clicks is not.
    @Test("Silence artifacts never reach an agent")
    func silenceNeverStartsARun() {
        var m = DictationStateMachine()
        runToTranscript(&m, text: "Thank you.")
        let effects = m.handle(.agentRequested("Thank you."))
        #expect(!effects.contains(.scheduleHandoffDelay))
        #expect(m.state == .notice(.noSpeech))
    }

    @Test("A Talk answer can hand off too, and takes its panel with it")
    func handoffFromTalk() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        m.handle(.talkModifierEngaged)
        m.handle(.minHoldElapsed)
        m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        m.handle(.transcriptReady(task))
        #expect(m.hasAnswer)

        let effects = m.handle(.agentRequested(task))
        #expect(effects == [.hideAnswerPanel, .endTalkThread, .scheduleHandoffDelay])
        #expect(!m.hasAnswer)
        #expect(m.state == .processing(.handingOff))
    }

    @Test("A handoff request outside formatting or answering is ignored")
    func strayHandoffIgnored() {
        var m = DictationStateMachine()
        #expect(m.handle(.agentRequested(task)).isEmpty)
        m.handle(.optionDown)
        #expect(m.handle(.agentRequested(task)).isEmpty)
        #expect(m.state == .recording(.hold, minHoldPassed: false))
    }

    @Test("With no room for another agent, the words go to the clipboard with the reason")
    func agentUnavailable() {
        var m = DictationStateMachine()
        runToTranscript(&m, text: task)
        let effects = m.handle(.agentUnavailable("Three agents are already running"))
        #expect(effects == [.endTalkThread, .rescueToClipboard, .scheduleNoticeDismiss])
        #expect(m.state == .notice(.copiedToClipboard(reason: "Three agents are already running")))
    }

    @Test("Text is rerouted to the clipboard when an agent took the focus")
    func insertRerouted() {
        var m = DictationStateMachine()
        runToTranscript(&m, text: "hello world this is a test")
        m.handle(.formatReady("Hello world, this is a test."))
        let effects = m.handle(.insertRerouted)
        #expect(effects == [.rescueToClipboard, .scheduleNoticeDismiss, .persist])
        if case .notice(.copiedToClipboard) = m.state {} else { Issue.record("expected a clipboard notice") }
        #expect(m.handle(.insertRerouted).isEmpty)
    }

    @Test("A new press during the window is ignored rather than stacking a second utterance")
    func pressDuringWindowIgnored() {
        var m = DictationStateMachine()
        runToTranscript(&m, text: task)
        m.handle(.agentRequested(task))
        #expect(m.handle(.optionDown).isEmpty)
        #expect(m.state == .processing(.handingOff))
    }

    // MARK: - Circle to ask

    @Test("A lasso drawn while recording turns the utterance into a question")
    func lassoMakesAQuestion() {
        var m = DictationStateMachine()
        m.handle(.optionDown)
        m.handle(.minHoldElapsed)
        m.handle(.regionSelected)
        #expect(m.mode == .talk)
        m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        let effects = m.handle(.transcriptReady("what is this spike"))
        #expect(effects == [.answer("what is this spike")])
        #expect(m.hasAnswer)
    }

    @Test("A lasso outside a recording changes nothing")
    func lassoWhileIdleIgnored() {
        var m = DictationStateMachine()
        #expect(m.handle(.regionSelected).isEmpty)
        #expect(m.mode == .dictate)
        #expect(m.state == .idle)
    }

    // MARK: - Ignored / no-op transitions

    @Test("Stray events in idle are ignored")
    func strayEventsIdle() {
        var m = DictationStateMachine()
        #expect(m.handle(.optionUp).isEmpty)
        #expect(m.handle(.transcriptReady("x")).isEmpty)
        #expect(m.handle(.insertFinished).isEmpty)
        #expect(m.state == .idle)
    }

    // MARK: Rewrite instruction

    @Test("A spoken change goes to the rewrite, never to the document")
    func rewriteInstruction() {
        var m = DictationStateMachine()
        #expect(m.handle(.rewriteInstructionStarted) == [.startCapture, .scheduleMinHoldTimer])
        m.handle(.minHoldElapsed)
        // Neither a circle nor another gesture turns it into something else.
        m.handle(.regionSelected)
        m.handle(.handoffModifierEngaged)
        #expect(m.mode == .rewrite)
        m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        #expect(m.handle(.transcriptReady("make it shorter")) == [.rewriteInstruction("make it shorter")])
        #expect(m.state == .idle)
        // The next press is dictation again.
        m.handle(.optionDown)
        #expect(m.mode == .dictate)
    }

    @Test("A silence artifact is not an instruction")
    func rewriteInstructionSilence() {
        var m = DictationStateMachine()
        m.handle(.rewriteInstructionStarted)
        m.handle(.minHoldElapsed)
        m.handle(.optionUp)
        m.handle(.captureFinished(hasSpeech: true))
        #expect(m.handle(.transcriptReady("Thank you.")) == [.scheduleNoticeDismiss])
        #expect(m.state == .notice(.noSpeech))
    }

    // MARK: Stopping by voice

    private func handsFree() -> DictationStateMachine {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.optionUp); m.handle(.optionDown)
        return m
    }

    @Test("\"Okay, stop\" ends a hands-free recording and isn't typed")
    func voiceStop() {
        var m = handsFree()
        #expect(m.handle(.stopPhraseHeard) == [.stopCapture, .playStopSound])
        m.handle(.captureFinished(hasSpeech: true))
        #expect(m.handle(.transcriptReady("Send it by Friday. Okay, stop.")) == [.format("Send it by Friday."), .endTalkThread])
    }

    @Test("Ended with the keys, the same words are dictation")
    func keysKeepThePhrase() {
        var m = handsFree()
        m.handle(.stopPhraseHeard); m.handle(.captureFinished(hasSpeech: true)); m.handle(.transcriptReady("Okay, stop."))
        #expect(m.state == .idle)
        m.handle(.optionDown); m.handle(.optionUp); m.handle(.optionDown)
        m.handle(.optionDown)
        m.handle(.captureFinished(hasSpeech: true))
        #expect(m.handle(.transcriptReady("He said okay, stop.")) == [.format("He said okay, stop."), .endTalkThread])
    }

    @Test("Holding the keys, the phrase does nothing")
    func holdIgnoresIt() {
        var m = DictationStateMachine()
        m.handle(.optionDown); m.handle(.minHoldElapsed)
        #expect(m.handle(.stopPhraseHeard) == [])
        #expect(m.state == .recording(.hold, minHoldPassed: true))
    }
}
