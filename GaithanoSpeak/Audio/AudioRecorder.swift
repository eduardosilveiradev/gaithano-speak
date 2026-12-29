import Foundation
import AVFoundation
import AppKit

/// Captures microphone audio via AVAudioEngine, converts to 16 kHz mono Float32
/// (what the STT engines want), accumulates samples, and publishes RMS levels for
/// the waveform overlay.
final class AudioRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                             sampleRate: 16_000,
                                             channels: 1,
                                             interleaved: false)!
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    private var samples: [Float] = []
    private var isRunning = false

    private var levelContinuation: AsyncStream<Float>.Continuation?
    /// A stream of 0...1 RMS levels for the waveform. Recreated per recording.
    private(set) var levels: AsyncStream<Float> = AsyncStream { _ in }

    init() {
        // The engine stops itself when the input changes under it: a headset connecting,
        // or Bluetooth switching to its microphone mode because we just opened it. Left
        // alone, the rest of the recording is silence behind a live overlay.
        // Handled off the notification's own queue, where touching the engine can deadlock.
        _ = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                   object: engine, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { self?.reopenInput() }
        }
    }

    // MARK: - Permission

    static func microphoneAuthorized() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static func requestMicrophoneAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    // MARK: - Lifecycle

    /// Placeholder for engine warm-up. We deliberately do NOT call
    /// `engine.prepare()` here: preparing before a microphone/input device is
    /// available throws an AVFoundation exception. Warm-up happens on first
    /// `start()`, by which point mic permission has been granted.
    func prewarm() {}

    func start() throws {
        // Bail cleanly if there's no input device (e.g. no mic / permission not
        // yet granted) rather than letting AVAudioEngine assert and crash.
        guard AVCaptureDevice.default(for: .audio) != nil else {
            throw AudioError.noInputDevice
        }

        lock.lock()
        samples.removeAll(keepingCapacity: true)
        isRunning = true
        lock.unlock()

        levels = AsyncStream { continuation in
            self.levelContinuation = continuation
        }

        do {
            try openInput()
        } catch {
            _ = stop()
            throw error
        }
    }

    /// Carry on with whatever the input is now, keeping what was already said.
    private func reopenInput() {
        guard isRunning, !engine.isRunning else { return }
        Log.audio.notice("Audio input changed mid-recording; reopening it")
        do {
            try openInput()
        } catch {
            Log.audio.error("Couldn't reopen the input: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func openInput() throws {
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let inputFormat = input.inputFormat(forBus: 0)
        // An input that is going away reports 0 Hz, which crashes the tap.
        guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
            throw AudioError.noInputDevice
        }
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)

        input.installTap(onBus: 0, bufferSize: 2_048, format: inputFormat) { [weak self] buffer, _ in
            self?.handle(buffer: buffer, inputFormat: inputFormat)
        }

        engine.prepare()
        try engine.start()
        Log.audio.info("Audio engine started at \(inputFormat.sampleRate, privacy: .public) Hz")
    }

    /// Stop and return the captured 16 kHz mono samples.
    @discardableResult
    func stop() -> [Float] {
        guard isRunning else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        levelContinuation?.finish()
        lock.lock()
        isRunning = false
        let captured = samples
        lock.unlock()
        Log.audio.info("Captured \(captured.count) samples (\(Double(captured.count) / 16_000.0, format: .fixed(precision: 2)) s)")
        return captured
    }

    /// The newest `seconds` of the recording so far.
    func tail(seconds: TimeInterval) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        return Array(samples.suffix(Int(seconds * 16_000)))
    }

    func discard() {
        _ = stop()
        lock.lock()
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    // MARK: - Tap handling

    private func handle(buffer: AVAudioPCMBuffer, inputFormat: AVAudioFormat) {
        guard let converter else { return }
        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1
        guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if let error {
            Log.audio.error("Convert failed: \(error.localizedDescription, privacy: .public)")
            return
        }

        guard let channel = out.floatChannelData?[0] else { return }
        let frames = Int(out.frameLength)
        guard frames > 0 else { return }

        var chunk = [Float](repeating: 0, count: frames)
        for i in 0..<frames { chunk[i] = channel[i] }

        lock.lock()
        samples.append(contentsOf: chunk)
        lock.unlock()

        // RMS → normalized level for the waveform.
        var sum: Float = 0
        for v in chunk { sum += v * v }
        let rms = (frames > 0) ? (sum / Float(frames)).squareRoot() : 0
        let level = min(1, rms * 12)
        levelContinuation?.yield(level)
    }
}

enum AudioError: Error {
    case noInputDevice
}
