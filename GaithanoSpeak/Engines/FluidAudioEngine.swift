import Foundation
import SpeakCore
import FluidAudio

/// On-device STT via NVIDIA Parakeet TDT v3 (CoreML/ANE) through FluidAudio.
/// Models (CC-BY-4.0) are downloaded on first use and cached by FluidAudio.
actor FluidAudioEngine: TranscriptionEngine {
    nonisolated let id: EngineID = .parakeet

    private var manager: AsrManager?
    /// The load in flight, shared by the launch-time `prepare` and any dictation that
    /// arrives before it is done.
    private var loading: Task<AsrManager, Error>?

    var isReady: Bool { manager != nil }

    func prepare(progress: @Sendable @escaping (Double) -> Void) async throws {
        progress(0.05)
        _ = try await loadedManager()
        progress(1)
    }

    /// Waits for the model rather than failing without it: the words are already
    /// recorded, and an error here throws them away. A load that failed is tried again
    /// by the next caller.
    private func loadedManager() async throws -> AsrManager {
        if let manager { return manager }
        let task = loading ?? Task {
            Log.engine.info("Loading Parakeet models…")
            let models = try await AsrModels.downloadAndLoad(version: .v3)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            Log.engine.info("Parakeet ready")
            return manager
        }
        loading = task
        defer { if loading == task { loading = nil } }
        let loaded = try await task.value
        manager = loaded
        return loaded
    }

    func transcribe(_ samples: [Float], sampleRate: Int) async throws -> Transcript {
        let manager = try await loadedManager()
        let signpost = Log.signposter
        let state = signpost.beginInterval("asr")
        defer { signpost.endInterval("asr", state) }

        // Fresh decoder state per utterance (non-streaming push-to-talk).
        var decoderState = try TdtDecoderState()
        // Parakeet refuses clips under 300 ms, and a trimmed "yes" can be shorter than
        // that. Half a second of tail silence costs nothing and keeps the word.
        let padded = samples + [Float](repeating: 0, count: max(0, sampleRate / 2 - samples.count))
        let result = try await manager.transcribe(padded, decoderState: &decoderState)
        let duration = Double(samples.count) / Double(sampleRate)
        return Transcript(text: result.text, audioDuration: duration, language: nil)
    }

    /// A whole file, read in pieces from disk, so an hour-long recording costs no more
    /// memory than a short one.
    func transcribe(file url: URL) async throws -> String {
        let manager = try await loadedManager()
        let audio = try await AudioTrack.readable(url)
        defer { if audio.isTemporary { try? FileManager.default.removeItem(at: audio.url) } }
        try Task.checkCancellation()
        var decoderState = try TdtDecoderState()
        return try await manager.transcribe(audio.url, decoderState: &decoderState).text
    }
}
