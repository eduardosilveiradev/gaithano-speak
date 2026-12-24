import Foundation
import AVFoundation
import SpeakCore

/// Reads answers out loud.
///
/// Only *answers* — Talk replies. Dictation is never spoken: the
/// user's own words being read back while they are being typed into a document is noise
/// with no purpose, and the dictation path is latency-critical in a way this is not.
///
/// Two implementations, picked by `SpeechEngineID`. The system one is always available
/// and starts instantly; the Qwen one sounds enormously better and needs a resident
/// Python process holding four gigabytes of weights. That tradeoff is the user's to
/// make, which is why it is a setting and not a decision baked in here.
@MainActor
protocol SpeechOutput: AnyObject {
    /// Speak, interrupting anything already in progress. Returns as soon as the
    /// utterance has been handed off, not when it finishes.
    func speak(_ text: String, config: SpeechConfig)
    /// Add to what is already being said, keeping order.
    ///
    /// This is what streaming needs. Synthesis runs at about 1× realtime, so waiting
    /// for a complete answer means the voice starts only once the whole thing has
    /// arrived and then talks for as long again. Handing over one sentence at a time
    /// overlaps the two: the second sentence is generated while the first is being
    /// spoken, and the delay the user hears is one sentence rather than one answer.
    func enqueue(_ text: String, config: SpeechConfig)
    /// Stop immediately and drop anything queued. Called on Esc and whenever the
    /// answer panel goes away.
    func stop()
    /// Get ready to speak, at a moment when nobody is waiting. Cheap and idempotent.
    func prewarm(config: SpeechConfig)
}

// MARK: - System

/// `AVSpeechSynthesizer`. No setup, no dependency, no wait.
@MainActor
final class SystemSpeechOutput: SpeechOutput {
    private let synthesizer = AVSpeechSynthesizer()

    func speak(_ text: String, config: SpeechConfig) {
        stop()
        enqueue(text, config: config)
    }

    /// `AVSpeechSynthesizer` already keeps its own ordered queue, so streaming here is
    /// just not stopping first.
    func enqueue(_ text: String, config: SpeechConfig) {
        let utterance = AVSpeechUtterance(string: text)
        // AVSpeechUtteranceDefaultSpeechRate is ~0.5 and maps to roughly 175 wpm, which
        // is what the setting is expressed in — a number a person can reason about.
        utterance.rate = Float(config.rate / 175.0) * AVSpeechUtteranceDefaultSpeechRate
        utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        synthesizer.speak(utterance)
    }

    func stop() {
        guard synthesizer.isSpeaking else { return }
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// Nothing to warm — the system voice is already resident.
    func prewarm(config: SpeechConfig) {}
}

// MARK: - Qwen3-TTS

/// Qwen3-TTS through a resident `mlx-audio` sidecar.
///
/// The model takes ~13s to load and then synthesises at about 1× realtime, so the
/// process is started once and kept — see the header of `qwen_tts_server.py` for the
/// measurements and for why the protocol doesn't use stdout. `prewarm` is what makes
/// that load land somewhere harmless: it's called when the answer panel opens, so the
/// weights are resident by the time there is an answer to read.
///
/// Every failure path here is silent-but-logged rather than user-facing. Speech is a
/// garnish on an answer the user can already read; a dialog because a Python
/// environment moved would be far more disruptive than the missing audio.
@MainActor
final class QwenSpeechOutput: SpeechOutput {
    private var sidecar: Sidecar?
    /// Streamed chunks are scheduled back to back on one player node, so a clip
    /// boundary every second doesn't click. The time-pitch unit carries the rate
    /// setting: Qwen has no speaking-rate control of its own.
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    /// The format the graph is connected for, nil until the first chunk arrives.
    private var connectedFormat: AVAudioFormat?
    /// Fragments waiting to be synthesised, in the order they were handed over.
    private var pending: [String] = []
    /// Whether a drain loop is already consuming `pending`.
    private var draining = false
    /// Bumped on every `speak` and `stop`, so a chunk that arrives after the user
    /// has moved on is discarded instead of talking over the next thing.
    private var generation = 0
    /// Seconds of audio scheduled and not yet played.
    private var unplayed = 0.0
    /// Audio to queue before playback starts, or restarts after running dry.
    ///
    /// Streamed chunks arrive at roughly realtime, and measured in the app they landed
    /// ~0.25s after the previous one had finished — a stutter every second. Holding
    /// two chunks back costs ~1s before the first word and keeps generation ahead.
    private static let lead = 1.5
    /// Remembered so a failed start isn't retried on every single answer, which would
    /// mean a 13s process launch per utterance for a user whose Python is broken.
    private var startupFailed = false

    func prewarm(config: SpeechConfig) {
        _ = ensureSidecar(config: config)
    }

    func speak(_ text: String, config: SpeechConfig) {
        stop()
        enqueue(text, config: config)
    }

    /// Append one fragment. Synthesis is serialised and chunks are scheduled in the
    /// order they arrive, so fragments come out in the order they were handed over.
    func enqueue(_ text: String, config: SpeechConfig) {
        guard let sidecar = ensureSidecar(config: config) else { return }
        pending.append(text)
        drain(sidecar: sidecar, config: config)
    }

    /// One drain task at a time, taking the queue in order. It does not wait for
    /// playback: the next fragment is synthesised while this one is still being
    /// spoken, and the player node queues the audio. It used to wait for each clip to
    /// finish first, which made every chunk a full synthesis of silence followed by
    /// as long again of speech.
    private func drain(sidecar: Sidecar, config: SpeechConfig) {
        guard !draining else { return }
        draining = true
        let voice = config.voice.rawValue
        let rate = Float(max(0.5, min(2.0, config.rate / 175.0)))

        Task { [weak self] in
            while let self, !self.pending.isEmpty {
                let next = self.pending.removeFirst()
                let mine = self.generation
                let alive = await sidecar.synthesize(text: next, voice: voice, generation: mine) { [weak self] url in
                    await self?.schedule(url, generation: mine, rate: rate)
                }
                // A fragment shorter than the lead is all there is: play it. Unless an
                // output-device change stopped the engine: `play()` would then crash.
                if mine == self.generation, self.unplayed > 0, self.engine.isRunning { self.playerNode.play() }
                // The process is gone. The rest of this answer goes with it, and the
                // next one starts a new one.
                if !alive {
                    self.pending.removeAll()
                    if self.sidecar === sidecar { self.sidecar = nil }
                }
            }
            self?.draining = false
        }
    }

    /// Queue one streamed chunk behind whatever is already playing.
    private func schedule(_ url: URL, generation chunkGeneration: Int, rate: Float) {
        defer { try? FileManager.default.removeItem(at: url) }
        // Discard a chunk that finished after the user moved on.
        guard chunkGeneration == generation else { return }
        do {
            let file = try AVAudioFile(forReading: url)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                frameCapacity: AVAudioFrameCount(file.length)) else { return }
            try file.read(into: buffer)
            if connectedFormat != file.processingFormat {
                if connectedFormat == nil {
                    engine.attach(playerNode)
                    engine.attach(timePitch)
                }
                engine.connect(playerNode, to: timePitch, format: file.processingFormat)
                engine.connect(timePitch, to: engine.mainMixerNode, format: file.processingFormat)
                connectedFormat = file.processingFormat
            }
            // Paused when idle, and stopped by an output-device change.
            if !engine.isRunning { try engine.start() }
            timePitch.rate = rate
            let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
            unplayed += seconds
            playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.played(seconds, generation: chunkGeneration) }
            }
            if !playerNode.isPlaying, unplayed >= Self.lead { playerNode.play() }
        } catch {
            Log.talk.error("Couldn't play synthesised speech: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Pause when the queue runs dry, so the next chunk waits for a lead again
    /// instead of playing the moment it lands and stuttering through the rest. The
    /// engine pauses too, so an idle app doesn't hold the output device open.
    private func played(_ seconds: Double, generation chunkGeneration: Int) {
        guard chunkGeneration == generation else { return }
        unplayed -= seconds
        if unplayed < 0.01 {
            unplayed = 0
            playerNode.pause()
            engine.pause()
        }
    }

    func stop() {
        generation += 1
        pending.removeAll()
        unplayed = 0
        // Nothing is attached until the first chunk, and every answer starts here.
        if connectedFormat != nil {
            // Drops every scheduled buffer, not just the one playing.
            playerNode.stop()
            engine.pause()
        }
        // Without this the sidecar keeps generating the old answer and the next one
        // queues behind it.
        sidecar?.cancel(below: generation)
    }

    /// Shut the sidecar down. Called when speech is switched off in Settings and at
    /// app exit — four gigabytes is not something to keep resident for a feature the
    /// user has just turned off.
    func shutdown() {
        stop()
        let running = sidecar
        sidecar = nil
        startupFailed = false
        Task { await running?.quit() }
    }

    private func ensureSidecar(config: SpeechConfig) -> Sidecar? {
        if let sidecar { return sidecar }
        guard !startupFailed else { return nil }
        guard let script = Self.scriptURL() else {
            Log.talk.error("qwen_tts_server.py isn't in the bundle — rebuild with Scripts/build-app.sh")
            startupFailed = true
            return nil
        }
        guard let python = Self.resolveInterpreter(explicit: config.pythonPath) else {
            Log.talk.error("No Python with mlx-audio found — set one in Settings")
            startupFailed = true
            return nil
        }
        let created = Sidecar(python: python, script: script)
        sidecar = created
        Task { [weak self] in
            if await created.start() { return }
            await MainActor.run {
                guard let self else { return }
                // Don't tear down a sidecar the user may have replaced in the meantime.
                if self.sidecar === created { self.sidecar = nil }
                self.startupFailed = true
            }
        }
        return created
    }

    /// The sidecar lives next to the other bundled resources. There is deliberately no
    /// fallback to a path inside the source tree: that would work on this machine and
    /// nowhere else, and would hide a broken build until someone else ran it.
    static func scriptURL() -> URL? {
        Bundle.main.url(forResource: "qwen_tts_server", withExtension: "py")
    }

    /// An explicit setting wins. Otherwise try the usual places and take the first one
    /// that both exists and can actually import `mlx_audio` — a Python that merely
    /// exists is the common case and the useless one.
    static func resolveInterpreter(explicit: String) -> URL? {
        let trimmed = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            // An explicit path is honoured even if the import check fails: the user
            // said to use this one, and a misconfigured venv should show up in the log
            // as the real error rather than as a silent fall-through to another Python.
            return FileManager.default.isExecutableFile(atPath: trimmed) ? URL(fileURLWithPath: trimmed) : nil
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for candidate in SpeechConfig.candidateInterpreters(home: home) {
            guard FileManager.default.isExecutableFile(atPath: candidate) else { continue }
            if canImportMLXAudio(URL(fileURLWithPath: candidate)) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
    }

    private static func canImportMLXAudio(_ python: URL) -> Bool {
        let process = Process()
        process.executableURL = python
        process.arguments = ["-c", "import mlx_audio"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Owns the Python process and serialises requests to it.
    ///
    /// An actor because the process is one resource with one stdin: two answers
    /// arriving close together must queue rather than interleave their JSON lines.
    /// `Process` isn't `Sendable`, so it is confined here and never handed out.
    private actor Sidecar {
        private let python: URL
        private let script: URL
        private let process = Process()
        private nonisolated let input = Pipe()
        private nonisolated let writeLock = NSLock()
        private let output = Pipe()
        private var started = false
        /// A `Process` runs once: launching it again is an exception nothing can catch.
        private var launched = false

        init(python: URL, script: URL) {
            self.python = python
            self.script = script
        }

        /// Launch and wait for the ready handshake. ~13s on a warm filesystem, which is
        /// why this is called from `prewarm` rather than from the first `speak`.
        func start() async -> Bool {
            guard !started else { return true }
            guard !launched else { return false }
            launched = true
            process.executableURL = python
            process.arguments = [script.path]
            process.standardInput = input
            process.standardOutput = output
            // Left inherited so the model's own progress chatter lands in the app log.
            var environment = ProcessInfo.processInfo.environment
            environment["PYTHONUNBUFFERED"] = "1"
            // Without this the tokenizers library forks a thread pool per generation and
            // spends the first second warning about it.
            environment["TOKENIZERS_PARALLELISM"] = "false"
            process.environment = environment

            do {
                try process.run()
            } catch {
                Log.talk.error("Couldn't start the TTS sidecar: \(error.localizedDescription, privacy: .public)")
                return false
            }

            guard let reply = readReply(), reply["ready"] as? Bool == true else {
                Log.talk.error("TTS sidecar failed to load its model")
                terminate()
                return false
            }
            started = true
            Log.talk.info("TTS sidecar ready")
            return true
        }

        /// Run one job, handing each streamed chunk to `onChunk` as it arrives and
        /// returning once the sidecar says the job is done (finished, cancelled, or
        /// failed). `onChunk` owns the file and deletes it. False when the process is gone.
        func synthesize(text: String, voice: String, generation: Int,
                        onChunk: @Sendable (URL) async -> Void) async -> Bool {
            if !started, await !start() { return false }
            let out = FileManager.default.temporaryDirectory
                .appendingPathComponent("gaithano-tts-\(UUID().uuidString)")
            let job: [String: Any] = ["text": text, "voice": voice, "out": out.path,
                                      "generation": generation]
            guard let data = try? JSONSerialization.data(withJSONObject: job) else { return true }

            guard send(data) else {
                started = false
                return false
            }
            while let reply = readReply() {
                if let path = reply["chunk"] as? String {
                    await onChunk(URL(fileURLWithPath: path))
                    continue
                }
                if reply["ok"] as? Bool != true {
                    let why = reply["error"] as? String ?? "unknown error"
                    Log.talk.error("TTS synthesis failed: \(why, privacy: .public)")
                }
                return true
            }
            started = false   // EOF: the process died.
            return false
        }

        /// Cancel every job from an earlier generation: the one in progress stops at
        /// its next chunk, and one not yet sent — `synthesize` waits for the model to
        /// load, this doesn't — is skipped when it arrives. Nonisolated because the
        /// actor is busy inside `synthesize` for exactly as long as this matters.
        nonisolated func cancel(below generation: Int) {
            _ = send(Data(#"{"command":"cancel","generation":\#(generation)}"#.utf8))
        }

        /// One line to the sidecar's stdin. Locked because `cancel` writes from
        /// outside the actor, and a job line over PIPE_BUF could otherwise interleave.
        @discardableResult
        nonisolated private func send(_ line: Data) -> Bool {
            writeLock.lock()
            defer { writeLock.unlock() }
            do {
                try input.fileHandleForWriting.write(contentsOf: line + Data("\n".utf8))
                return true
            } catch {
                Log.talk.error("TTS sidecar stdin closed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }

        func quit() {
            guard process.isRunning else { return }
            send(Data(#"{"command":"quit"}"#.utf8))
            terminate()
        }

        private func terminate() {
            started = false
            guard process.isRunning else { return }
            process.terminate()
        }

        /// One newline-terminated JSON object from the sidecar's private channel.
        ///
        /// Byte-at-a-time because there is no framing beyond the newline and a bulk read
        /// would block until the pipe filled. The volume is a handful of short objects
        /// per answer, so the syscall count is irrelevant next to a 4.5s synthesis.
        private func readReply() -> [String: Any]? {
            let handle = output.fileHandleForReading
            var buffer = Data()
            while true {
                guard let byte = try? handle.read(upToCount: 1), !byte.isEmpty else {
                    return nil   // EOF: the process died.
                }
                if byte.first == 0x0A { break }
                buffer.append(byte)
                // A runaway line means the protocol channel got polluted after all.
                if buffer.count > 64_000 { return nil }
            }
            return try? JSONSerialization.jsonObject(with: buffer) as? [String: Any]
        }
    }
}
