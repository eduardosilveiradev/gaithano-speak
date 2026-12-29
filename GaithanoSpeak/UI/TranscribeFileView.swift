import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Pick or drop a recording, get its text.
struct TranscribeFileView: View {
    let transcriber: FileTranscriber
    @State private var choosing = false
    @State private var dropTargeted = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 560, height: 460)
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in
            guard let file = urls.first(where: \.isFileURL) else { return false }
            start(file)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .padding(6)
                .opacity(dropTargeted ? 1 : 0)
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: FileTranscriber.types) { result in
            if case let .success(file) = result { start(file) }
        }
    }

    @ViewBuilder private var content: some View {
        switch transcriber.state {
        case .idle:
            ContentUnavailableView {
                Label("Drop an audio or video file here", systemImage: "waveform")
            } description: {
                Text("Your file is transcribed on this Mac and never uploaded.")
            } actions: {
                Button("Choose a File…") { choosing = true }.buttonStyle(.borderedProminent)
            }
        case let .working(name):
            VStack(spacing: 12) {
                ProgressView()
                Text("Transcribing “\(name)”…").lineLimit(1).truncationMode(.middle)
                Button("Cancel") { transcriber.cancel() }
            }
            .padding(.horizontal, 32)
        case let .failed(reason):
            ContentUnavailableView {
                Label("Couldn’t transcribe the file", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
            } actions: {
                Button("Choose a File…") { choosing = true }
            }
        case let .done(name, text):
            VStack(spacing: 0) {
                ScrollView {
                    Text(text)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                Divider()
                HStack {
                    Text(name).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose a File…") { choosing = true }
                    Button("Save…") { save(text, name: name) }
                    Button(copied ? "Copied" : "Copy") {
                        SmartInserter.copyToClipboard(text)
                        copied = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding()
            }
        }
    }

    private func start(_ file: URL) {
        copied = false
        transcriber.transcribe(file)
    }

    private func save(_ text: String, name: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = (name as NSString).deletingPathExtension + ".txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
    }
}
