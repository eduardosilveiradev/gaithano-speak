#if DEBUG
import SwiftUI
import AppKit
import SpeakCore

/// Draws every overlay and dock state to PNGs, so the UI can be checked without a
/// microphone, a model, or a second copy of the app grabbing the hotkey:
///
///     "build/Gaithano Speak.app/Contents/MacOS/GaithanoSpeak" --render-ui /tmp/shots
///
/// Debug builds only. Each state is hosted in a real offscreen window and given time
/// to settle, so measured sizes, scroll views and materials draw as they do on screen;
/// `--render-ui-static` uses ImageRenderer instead (one layout pass, no scroll views).
/// Either way the springs themselves are not exercised — only where they come to rest.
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
        isRendering = CommandLine.arguments.contains("--render-ui-static")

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
        coordinator.debugPose(state: .notice(.error("Circling needs Screen Recording. Turn it on in System Settings, then reopen the app. Your question is on the clipboard")))
        shoot("5b-notice-long")
        coordinator.debugPose(state: .processing(.handingOff),
                              handoff: "Restart checkout-svc on staging, then tell me if latency drops")
        shoot("6-handoff")
        coordinator.debugPose(state: .answerPresented, showsAnswerPanel: true,
                              answer: "That's a p95 spike to **2.4 s** at 14:00. The error under the chart explains it: `checkout-svc` ran out of database connections (64 of 64), so requests queued until one freed up.",
                              question: "What's this spike?",
                              history: [TalkTurn(role: .user, text: "Which service is this?"),
                                        TalkTurn(role: .assistant, text: "The chart is filtered to checkout-svc, the payment step of the store.")])
        shoot("7-answer")

        // Rewrite: the menu, the spoken change, the wait, the card and a notice.
        coordinator.debugPose(state: .idle)
        let rewrite = coordinator.rewrite
        var session = RewriteSession()
        let selected = "Hey so me and Tom was looking at the numbers and we think that the launch should maybe be pushed back a week or so"
        session.handle(.requestedWithText(selected))
        rewrite.debugPose(session)
        shoot("12-rewrite-menu")
        session.handle(.confirmed)
        rewrite.debugPose(session)
        shoot("13-rewriting")
        session.handle(.rewritten("Tom and I looked at the numbers. We think the launch should move back by about a week."))
        session.handle(.replaceUnsafe)
        rewrite.debugPose(session)
        shoot("14-rewrite-card")
        session = RewriteSession(styles: (1...12).map { RewriteStyle(id: "\($0)", name: $0 == 2 ? "Translate into Brazilian Portuguese and keep every product name in English" : "Style \($0)", instruction: "x") })
        session.handle(.requestedWithText(String(repeating: "averyveryverylongunbrokenword", count: 12)))
        rewrite.debugPose(session)
        shoot("15-rewrite-menu-full")
        session = RewriteSession()
        session.handle(.requested)
        session.handle(.selectionRead(nil))
        rewrite.debugPose(session)
        shoot("16-rewrite-nothing-selected")
        rewrite.debugPose(RewriteSession())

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

        fleet.debugPose(roster, cursors: [
            "a": AgentCursor(display: 1, point: CGPoint(x: 180, y: 140), clicks: 0, label: "Restart checkout-svc on staging,", tint: 0),
            "b": AgentCursor(display: 1, point: CGPoint(x: 420, y: 260), clicks: 0, label: "Book the Tahoe room", tint: 1),
        ])
        save(AgentCursorLayer(fleet: fleet), size: CGSize(width: 640, height: 420), name: "11-cursors", in: directory)

        renderWindows(into: directory)

        print("Rendered UI states to \(directory.path)")
    }

    /// The windows this app opens, with sample settings that are never saved.
    private static func renderWindows(into directory: URL) {
        let environment = AppEnvironment(preview: true)
        environment.settings.preferredFormatter = .claude
        environment.settings.rewriteStyles[2].shortcut = KeyShortcut(keyCode: 1, modifiers: [.control, .command], key: "S")
        environment.settings.snippets = [
            Snippet(trigger: "my address", text: "12 Sample Street\nSpringfield"),
            Snippet(trigger: "booking link", text: "https://cal.example.com/a-long-link-that-does-not-fit/30min?from=dictation"),
        ]
        environment.settings.appStyles = [
            AppStyle(bundleID: "com.apple.mail", appName: "Mail", tone: .formal, notes: "Use British spelling"),
            AppStyle(bundleID: "com.apple.MobileSMS", appName: "Messages", tone: .veryCasual),
            AppStyle(bundleID: "com.apple.Terminal", appName: "Terminal", tone: .basicCleanup),
        ]
        try? environment.database.save(DictationRecord(createdAt: Date(), rawText: "hello there", formattedText: "Hello there.",
                                                       durationSec: 2, wordCount: 2, engineID: "parakeet", formatterID: "claude"))
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            func window(_ name: String, _ size: CGSize, _ view: some View) {
                snapshotInWindow(view.frame(width: size.width, height: size.height)
                    .background(Color(nsColor: .windowBackgroundColor)),
                                 size: size, name: name + suffix, in: directory, dark: dark)
            }
            for pane in [SettingsView.Pane.dictation, .appStyles, .snippets, .rewrite] {
                window("20-settings-\(pane.rawValue)", CGSize(width: 700, height: 760),
                       SettingsView(environment: environment, pane: pane))
            }
            window("21-history", CGSize(width: 560, height: 520), HistoryView(environment: environment))
            let transcriber = environment.fileTranscriber
            let file = CGSize(width: 560, height: 460)
            transcriber.debugPose(.idle)
            window("22-transcribe", file, TranscribeFileView(transcriber: transcriber))
            transcriber.debugPose(.working(fileName: "Interview with a very long file name that goes on and on 2026-12-29.m4a"))
            window("23-transcribing", file, TranscribeFileView(transcriber: transcriber))
            transcriber.debugPose(.done(fileName: "Interview.m4a", text: String(repeating: "So the first thing we looked at was the queue. ", count: 40)))
            window("24-transcribed", file, TranscribeFileView(transcriber: transcriber))
            transcriber.debugPose(.failed("Couldn’t read notes.mov. Check that it plays in QuickTime Player, then try again."))
            window("25-transcribe-failed", file, TranscribeFileView(transcriber: transcriber))
        }
    }

    private static func save(_ view: some View, size: CGSize, name: String, in directory: URL) {
        let staged = stage(view, size: size)
        if !isRendering {
            snapshotInWindow(staged, size: size, name: name, in: directory)
            return
        }
        let renderer = ImageRenderer(content: staged)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("Couldn't render \(name)")
            return
        }
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }

    /// Host the view for real and let it settle: geometry is measured, the surface
    /// springs to its size. Materials draw as their tint only (`cacheDisplay` doesn't
/// composite the blur), which the near-black HUD fill makes close to the real thing.
    private static func snapshotInWindow(_ view: some View, size: CGSize, name: String, in directory: URL, dark: Bool? = nil) {
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        if let dark { window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        defer { window.orderOut(nil) }
        guard let content = window.contentView,
              let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            print("Couldn't capture \(name)")
            return
        }
        try? png.write(to: directory.appendingPathComponent("\(name).png"))
    }

    private static func stage(_ view: some View, size: CGSize) -> some View {
        view
            .frame(width: size.width, height: size.height)
            .background(
                LinearGradient(colors: [Color(red: 0.17, green: 0.22, blue: 0.36), Color(red: 0.08, green: 0.08, blue: 0.10),
                                        Color(red: 0.33, green: 0.20, blue: 0.15)],
                               startPoint: .topLeading, endPoint: .bottomTrailing))
            .environment(\.colorScheme, .dark)
    }
}
#endif
