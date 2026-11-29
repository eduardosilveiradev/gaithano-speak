import SwiftUI
import SpeakCore

enum OnboardingWindow {
    @MainActor
    static func show(environment: AppEnvironment) {
        WindowManager.present(id: "onboarding", title: "Welcome to Gaithano Speak",
                              size: NSSize(width: 540, height: 600)) {
            OnboardingView(environment: environment)
        }
    }
}

/// First run: three permissions, one download, and a practice run with the real keys.
struct OnboardingView: View {
    @Bindable var environment: AppEnvironment
    @State private var micGranted = PermissionsService.microphoneGranted
    @State private var axGranted = PermissionsService.accessibilityGranted
    @State private var screenGranted = PermissionsService.screenRecordingGranted
    @State private var pollTimer: Timer?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Set up Gaithano Speak")
                    .font(.system(size: 24, weight: .bold))
                Text("Three permissions and one download. Speech is recognised on this Mac; text only leaves it if you pick a cloud model.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 10)

            step(number: 1, title: "Microphone", detail: "To hear you while you hold the keys.", done: micGranted) {
                Button("Allow") { Task { micGranted = await PermissionsService.requestMicrophone() } }
                    .buttonStyle(.borderedProminent)
            }
            step(number: 2, title: "Accessibility", detail: "To notice the shortcut and type for you.", done: axGranted) {
                Button("Open Settings") {
                    PermissionsService.promptAccessibility()
                    PermissionsService.openAccessibilitySettings()
                }
            }
            step(number: 3, title: "Screen Recording", detail: "Optional. Reads only what you circle, only when you circle it.", done: screenGranted) {
                Button("Allow") {
                    if !PermissionsService.requestScreenRecording() { PermissionsService.openScreenRecordingSettings() }
                }
            }
            step(number: 4, title: "Speech model", detail: "Parakeet, on this Mac.", done: environment.modelManager.isReady) {
                modelControl
            }

            practice.padding(.top, 8)

            Spacer(minLength: 0)

            HStack {
                Spacer()
                Button("Done") {
                    environment.completeOnboarding()
                    WindowManager.close(id: "onboarding")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!(micGranted && axGranted))
            }
        }
        .padding(28)
        .frame(width: 540, height: 600)
        .animation(reduceMotion ? GS.Motion.reduced : GS.Motion.grow, value: [micGranted, axGranted, screenGranted, environment.modelManager.isReady])
        .onAppear(perform: startPolling)
        .onDisappear {
            pollTimer?.invalidate()
            // Closed with permissions in place (Done or the window's X) → never
            // auto-pop again. If permissions are still missing we leave it unset so
            // the essential setup can resurface on the next launch.
            if micGranted && axGranted { environment.completeOnboarding() }
        }
    }

    /// The keys press down while the user actually holds them — the first moment the
    /// app answers back, and proof the shortcut is wired up before any text appears.
    private var practice: some View {
        let holding = environment.coordinator.state.isRecording
        return HStack(spacing: 16) {
            HStack(spacing: 4) {
                ForEach(["⌃", "⌥"], id: \.self) { key in
                    Text(key)
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 40, height: 36)
                        .foregroundStyle(holding ? Color(nsColor: .windowBackgroundColor) : .primary)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(holding ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary)))
                        .offset(y: holding && !reduceMotion ? 2 : 0)
                }
            }
            .animation(.easeOut(duration: 0.12), value: holding)
            VStack(alignment: .leading, spacing: 3) {
                Text(holding ? "Listening. Say a sentence, then let go." : "Try it")
                    .font(.headline)
                    .contentTransition(.opacity)
                Text("Hold left Control and left Option, speak, and let go. Your words are typed wherever the cursor is. Drag while holding to circle something and ask about it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quaternary.opacity(0.6)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var modelControl: some View {
        switch environment.modelManager.status {
        case .ready:
            EmptyView()
        case .downloading(let mb):
            HStack { ProgressView().controlSize(.small); Text("\(mb) MB").monospacedDigit() }
        case .loading:
            HStack { ProgressView().controlSize(.small); Text("Loading") }
        case .failed:
            Button("Retry") { environment.prepareModels() }
        case .notLoaded:
            Button("Download") { environment.prepareModels() }
        }
    }

    private func step<Control: View>(number: Int, title: String, detail: String, done: Bool,
                                     @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(done ? AnyShapeStyle(Color.green) : AnyShapeStyle(.quaternary)).frame(width: 28, height: 28)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .transition(.scale(scale: 0.25).combined(with: .opacity))
                } else {
                    Text("\(number)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        .transition(.opacity)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if done {
                Text("Done").font(.caption).foregroundStyle(.secondary)
            } else {
                control()
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary.opacity(0.45)))
        .accessibilityElement(children: .contain)
    }

    private func startPolling() {
        pollTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            MainActor.assumeIsolated {
                micGranted = PermissionsService.microphoneGranted
                axGranted = PermissionsService.accessibilityGranted
                screenGranted = PermissionsService.screenRecordingGranted
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }
}
