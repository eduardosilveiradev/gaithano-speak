#if DEBUG
import SwiftUI
import AppKit
import SpeakCore

/// Draws every overlay and dock state to PNGs, so the UI can be checked without a
/// microphone, a model, or a second copy of the app grabbing the hotkey:
///
///     "build/Gaithano Speak.app/Contents/MacOS/GaithanoSpeak" --render-ui /tmp/shots
///
/// Debug builds only. Offscreen rendering gets a single layout pass, so springs and
/// transitions are not exercised here — only the settled look of each state.
@MainActor
enum UIRenderHarness {
    static var isRendering = false

    nonisolated static func runIfRequested(_ arguments: [String] = CommandLine.arguments) {
        guard let index = arguments.firstIndex(of: "--render-ui"), index + 1 < arguments.count else { return }
        let directory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            render(into: directory)
        }
        exit(0)
    }

    private static func render(into directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        isRendering = true

        let coordinator = RecordingCoordinator(engine: FluidAudioEngine(),
                                               database: try! AppDatabase.inMemory(),
                                               hotkeyMonitor: HotkeyMonitor(),
                                               settings: .default)
        let layout = OverlayLayout()
        let levels: [Float] = (0..<32).map { i in Float(0.15 + 0.6 * abs(sin(Double(i) * 0.55)) * (0.6 + 0.4 * sin(Double(i) * 1.7))) }
        let overlaySize = CGSize(width: 640, height: 420)

        func shoot(_ name: String) {
            save(OverlayRootView(coordinator: coordinator, layout: layout), size: overlaySize, name: name, in: directory)
        }

        coordinator.debugPose(state: .recording(.hold, minHoldPassed: true), levels: levels)
        shoot("1-listening")
        coordinator.debugPose(state: .recording(.hold, minHoldPassed: true), levels: levels, lassoPhase: .settled)
        shoot("2-listening-circled")
        coordinator.debugPose(state: .recording(.locked, minHoldPassed: true), levels: levels)
        shoot("3-hands-free")
        coordinator.debugPose(state: .processing(.formatting))
        shoot("4-thinking")
        coordinator.debugPose(state: .notice(.copiedToClipboard(reason: "An agent switched apps, so it's on your clipboard")))
        shoot("5-notice")
        coordinator.debugPose(state: .processing(.handingOff),
                              handoff: "Restart checkout-svc on staging, then tell me if latency drops")
        shoot("6-handoff")
        coordinator.debugPose(state: .answerPresented, showsAnswerPanel: true,
                              answer: "That's a p95 spike to **2.4 s** at 14:00. The error under the chart explains it: `checkout-svc` ran out of database connections (64 of 64), so requests queued until one freed up.",
                              question: "What's this spike?",
                              history: [TalkTurn(role: .user, text: "Which service is this?"),
                                        TalkTurn(role: .assistant, text: "The chart is filtered to checkout-svc, the payment step of the store.")])
        shoot("7-answer")

        // The dock, collapsed and open.
        let fleet = coordinator.agents
        var roster = AgentRoster()
        let t0 = Date().addingTimeInterval(-34)
        roster.start(id: "a", request: "Restart checkout-svc on staging, then tell me if latency drops", at: t0)
        roster.apply(.step(AgentStep(id: "s1", call: AgentToolCall(id: "s1", server: .macos, tool: "open_app", target: "Google Chrome", arguments: ["app": "Google Chrome"]), status: .completed)), to: "a")
        roster.apply(.step(AgentStep(id: "s2", call: AgentToolCall(id: "s2", server: .chrome, tool: "browser_navigate", target: "deploy.internal/staging", arguments: ["url": "https://deploy.internal/staging/checkout-svc"]), status: .completed)), to: "a")
        let click = AgentToolCall(id: "s3", server: .chrome, tool: "browser_click", target: "Restart service", arguments: ["element": "Restart service"])
        roster.apply(.step(AgentStep(id: "s3", call: click, status: .awaitingApproval)), to: "a")
        roster.apply(.approvalRequested(AgentApprovalRequest(id: "approval-s3", call: click, category: .unknown,
                                                             reason: "Restarts checkout-svc on staging. Live requests drop for a few seconds.")), to: "a")
        roster.start(id: "b", request: "Book the Tahoe room at 3 for a postmortem", at: Date().addingTimeInterval(-9))
        roster.apply(.step(AgentStep(id: "b1", call: AgentToolCall(id: "b1", server: .chrome, tool: "browser_navigate", target: "calendar.google.com"), status: .planned, result: "Waiting for the screen")), to: "b")
        roster.start(id: "c", request: "Turn off the living room lights", at: Date().addingTimeInterval(-80))
        roster.apply(.step(AgentStep(id: "c1", call: AgentToolCall(id: "c1", server: .smartthings, tool: "send_device_command", target: "Living Room Lamp"), status: .completed)), to: "c")
        roster.apply(.responseFinished("Both living room lights are off."), to: "c")
        fleet.debugPose(roster)

        let dock = DockState()
        let dockSize = CGSize(width: 460, height: 640)
        save(AgentDockView(fleet: fleet, dock: dock, onCopy: { _ in }, onInsert: { _ in }), size: CGSize(width: 460, height: 120), name: "8-dock-collapsed", in: directory)
        dock.expanded = true
        save(AgentDockView(fleet: fleet, dock: dock, onCopy: { _ in }, onInsert: { _ in }), size: dockSize, name: "9-dock-open", in: directory)
        dock.selectedID = "c"
        save(AgentDockView(fleet: fleet, dock: dock, onCopy: { _ in }, onInsert: { _ in }), size: dockSize, name: "10-dock-result", in: directory)

        print("Rendered UI states to \(directory.path)")
    }

    private static func save(_ view: some View, size: CGSize, name: String, in directory: URL) {
        let staged = view
            .frame(width: size.width, height: size.height)
            .background(
                LinearGradient(colors: [Color(red: 0.17, green: 0.22, blue: 0.36), Color(red: 0.08, green: 0.08, blue: 0.10),
                                        Color(red: 0.33, green: 0.20, blue: 0.15)],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: staged)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("Couldn't render \(name)")
            return
        }
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
#endif
