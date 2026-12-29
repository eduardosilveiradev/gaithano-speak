import AVFoundation
import Observation
import UniformTypeIdentifiers
import SpeakCore

/// Turns a recording on disk into text with the same on-device model as dictation.
@MainActor
@Observable
final class FileTranscriber {
    enum State: Equatable {
        case idle
        case working(fileName: String)
        case done(fileName: String, text: String)
        case failed(String)
    }

    private(set) var state: State = .idle
    @ObservationIgnored private let engine: FluidAudioEngine
    @ObservationIgnored private var task: Task<Void, Never>?

    static let types: [UTType] = [.audio, .movie]

    init(engine: FluidAudioEngine) {
        self.engine = engine
    }

    func transcribe(_ url: URL) {
        task?.cancel()
        let name = url.lastPathComponent
        state = .working(fileName: name)
        task = Task { [weak self, engine] in
            let result: State
            do {
                let text = try await engine.transcribe(file: url)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                result = text.isEmpty ? .failed("No speech found in \(name).") : .done(fileName: name, text: text)
            } catch {
                Log.engine.error("File transcription failed: \(error.localizedDescription, privacy: .public)")
                result = .failed("Couldn’t read \(name). Check that it plays in QuickTime Player, then try again.")
            }
            guard !Task.isCancelled else { return }
            self?.state = result
        }
    }

    func cancel() {
        task?.cancel()
        state = .idle
    }

    #if DEBUG
    func debugPose(_ state: State) { self.state = state }
    #endif
}

/// The audio of a file as something `AVAudioFile` can open. It reads audio files and
/// MP4; other video (QuickTime `.mov`) has its sound copied out first.
enum AudioTrack {
    static func readable(_ url: URL) async throws -> (url: URL, isTemporary: Bool) {
        if (try? AVAudioFile(forReading: url)) != nil { return (url, false) }
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: url),
                                                presetName: AVAssetExportPresetAppleM4A) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("gaithano-\(UUID().uuidString).m4a")
        do {
            try await export.export(to: copy, as: .m4a)
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
        return (copy, true)
    }
}
