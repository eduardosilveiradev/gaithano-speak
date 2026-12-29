import SwiftUI
import AppKit
import SpeakCore

/// Where the overlay window currently sits, so global lasso points can be drawn in it.
@MainActor
@Observable
final class OverlayLayout {
    var screenFrame: NSRect = .zero
    var primaryHeight: CGFloat = 0
}

/// Everything drawn in the centre of the screen: the lasso, and the one surface that is
/// the capsule while listening and grows into the answer or the handoff card.
///
/// Built once and observing the coordinator directly. Rebuilding the tree from outside
/// on every frame — what the overlay used to do — gives every view a new identity, so
/// nothing could animate from where it was.
struct OverlayRootView: View {
    let coordinator: RecordingCoordinator
    let layout: OverlayLayout

    var body: some View {
        ZStack(alignment: .bottom) {
            if coordinator.lassoPhase != .none {
                LassoView(points: localLassoPoints, phase: coordinator.lassoPhase)
            }
            CenterSurface(coordinator: coordinator)
                .padding(.bottom, 96)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    /// Lasso points arrive in global CoreGraphics space (top-left of the primary
    /// display); this view's origin is the top-left of the screen it covers.
    private var localLassoPoints: [CGPoint] {
        let frame = layout.screenFrame
        return coordinator.lassoPoints.map {
            CGPoint(x: $0.x - frame.minX, y: frame.maxY - (layout.primaryHeight - $0.y))
        }
    }
}

// MARK: - The surface

/// What the centre surface is showing. Only a change of kind animates the surface's
/// shape; a level change inside one kind (a waveform frame) does not.
private enum SurfaceKind: Hashable {
    case hidden, listening, thinking, typing, handoff, answer, notice
    case rewriteMenu, rewriting, rewriteResult, rewriteNotice
}

private struct CenterSurface: View {
    let coordinator: RecordingCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var kind: SurfaceKind {
        if coordinator.showsAnswerPanel { return .answer }
        switch coordinator.state {
        case .recording, .awaitingLockTap: return .listening
        case .processing(.inserting): return .typing
        case .processing(.handingOff): return .handoff
        case .processing: return .thinking
        case .notice where !coordinator.rewrite.isVisible: return .notice
        case .notice, .idle, .blockedSecureInput, .answerPresented: return rewriteKind
        }
    }

    private var rewriteKind: SurfaceKind {
        switch coordinator.rewrite.state {
        case .idle, .reading, .listening: .hidden
        case .choosing: .rewriteMenu
        case .rewriting, .replacing: .rewriting
        case .presenting: .rewriteResult
        case .notice: .rewriteNotice
        }
    }

    var body: some View {
        ZStack {
            if kind != .hidden {
                MorphSurface(key: kind) { content }
                    .transition(reduceMotion ? .opacity : .opacity
                        .combined(with: .scale(scale: 0.92, anchor: .bottom))
                        .combined(with: .modifier(active: BlurFade(active: true), identity: BlurFade(active: false))))
            }
        }
        .animation(reduceMotion ? GS.Motion.reduced : GS.Motion.grow, value: kind == .hidden)
    }

    @ViewBuilder private var content: some View {
        switch kind {
        case .listening: ListeningPill(coordinator: coordinator)
        case .thinking: StatusPill(text: "Thinking") { ThinkingDots() }
        case .typing: StatusPill(text: "Typing") { ProgressView().controlSize(.small).tint(GS.Palette.text1) }
        case .handoff: HandoffCard(coordinator: coordinator)
        case .answer: AnswerCard(coordinator: coordinator)
        case .notice: NoticePill(state: coordinator.state)
        case .rewriteMenu: RewriteMenuCard(rewrite: coordinator.rewrite)
        case .rewriting: StatusPill(text: "Rewriting") { ThinkingDots() }
        case .rewriteResult: RewriteResultCard(rewrite: coordinator.rewrite)
        case .rewriteNotice:
            if case let .notice(text) = coordinator.rewrite.state { NoticePill(state: .notice(.error(text))) }
        case .hidden: EmptyView()
        }
    }
}

/// One rounded surface that changes shape to fit whatever it holds.
///
/// The surface is sized from the current content's measured size, with a spring, and
/// the content swaps inside it. Letting the content size the surface directly would
/// size it to old and new together for as long as the swap runs, then snap.
struct MorphSurface<Key: Hashable, Content: View>: View {
    let key: Key
    var alignment: Alignment = .bottom
    @ViewBuilder var content: () -> Content

    @State private var size: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if DEBUG
        // An offscreen render gets one layout pass and never runs the measurement
        // below, so it is sized directly by its content.
        if UIRenderHarness.isRendering {
            content().fixedSize()
                .background(HUDBackground())
                .clipShape(RoundedRectangle(cornerRadius: GS.Radius.surface, style: .continuous))
        } else {
            measured
        }
        #else
        measured
        #endif
    }

    private var measured: some View {
        ZStack(alignment: alignment) {
            content()
                .fixedSize()
                .id(key)
                .transition(.surfaceContent(reduce: reduceMotion))
                .onGeometryChange(for: CGSize.self, of: { $0.size }) { new in
                    if size == .zero {
                        size = new
                    } else {
                        let growing = new.width * new.height >= size.width * size.height
                        withAnimation(GS.Motion.size(growing: growing, reduce: reduceMotion)) { size = new }
                    }
                }
        }
        .frame(width: size.width, height: size.height, alignment: alignment)
        .background(HUDBackground())
        .clipShape(RoundedRectangle(cornerRadius: GS.Radius.surface, style: .continuous))
        .animation(reduceMotion ? GS.Motion.reduced : GS.Motion.grow, value: key)
    }
}

// MARK: - Pills

private struct ListeningPill: View {
    let coordinator: RecordingCoordinator

    private var handsFree: Bool { coordinator.state == .recording(.locked, minHoldPassed: true) }
    private var circled: Bool { coordinator.lassoPhase == .settled }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(handsFree ? GS.Palette.text1 : GS.Palette.recording)
                .frame(width: 8, height: 8)
                .background(Circle().fill((handsFree ? GS.Palette.text1 : GS.Palette.recording).opacity(0.18)).frame(width: 14, height: 14))
            Waveform(samples: coordinator.levelHistory, barCount: circled ? 14 : 22)
            if circled {
                Label("1 region", systemImage: "circle.dashed")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(GS.Palette.text1)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(GS.Palette.raise2))
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            if coordinator.agentKeyed {
                Label("Agent", systemImage: "square.grid.2x2")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(GS.Palette.text1)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(GS.Palette.raise2))
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            if coordinator.mode == .rewrite {
                Label("Rewrite", systemImage: "pencil.line")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(GS.Palette.text1)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Capsule().fill(GS.Palette.raise2))
            }
            if handsFree {
                Text(coordinator.settings.voiceStopEnabled ? "Say “okay, stop” to finish" : "Hands-free")
                    .font(GS.Typeface.caption).foregroundStyle(GS.Palette.text2)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .animation(GS.Motion.grow, value: circled)
        .animation(GS.Motion.grow, value: coordinator.agentKeyed)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(coordinator.mode == .rewrite ? "Listening for your rewrite instructions"
                            : coordinator.agentKeyed ? "Listening, for an agent"
                            : circled ? "Listening, region circled" : "Listening")
    }
}

private struct StatusPill<Glyph: View>: View {
    var text: String
    @ViewBuilder var glyph: () -> Glyph

    var body: some View {
        HStack(spacing: 10) {
            glyph()
            Text(text).font(GS.Typeface.bodyMedium).foregroundStyle(GS.Palette.text1)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }
}

private struct NoticePill: View {
    var state: DictationState

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
            // Wraps instead of truncating: a notice's last clause is usually where the
            // words went ("…on the clipboard"), and cutting it loses the one fact the
            // user needs. The surface sizes content at its ideal size, where text is
            // one line, so a long notice gets a definite width to wrap in.
            Text(text).font(GS.Typeface.bodyMedium).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: wraps ? Self.textWidth : nil, alignment: .leading)
        }
        .foregroundStyle(isNoSpeech ? GS.Palette.text2 : GS.Palette.text1)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(minHeight: 40)
    }

    private var isNoSpeech: Bool { state == .notice(.noSpeech) }

    /// 480pt pill less the padding and the icon.
    private static let textWidth: CGFloat = 425

    private var wraps: Bool {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]).width > Self.textWidth
    }

    private var symbol: String {
        switch state {
        case .notice(.noSpeech): return "waveform.slash"
        case .notice(.copiedToClipboard): return "doc.on.clipboard"
        default: return "exclamationmark.triangle"
        }
    }

    private var text: String {
        switch state {
        case .notice(.noSpeech): return "Didn't catch that"
        case let .notice(.copiedToClipboard(reason)): return reason
        case let .notice(.error(message)): return message
        default: return ""
        }
    }
}

/// Three dots breathing in sequence while a model works. Static under Reduce Motion.
struct ThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    let phase = reduceMotion ? 0.6 : (sin((t - Double(i) * 0.14) * 2 * .pi / 1.1) + 1) / 2
                    Circle()
                        .fill(GS.Palette.text1)
                        .frame(width: 5, height: 5)
                        .opacity(0.22 + 0.73 * phase)
                        .offset(y: reduceMotion ? 0 : -2 * phase)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The microphone level, newest on the right, mirrored around the centre line and
/// strongest in the middle — an equalizer, not a progress bar.
struct Waveform: View {
    var samples: [Float]
    var barCount = 22
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Bars, not a Canvas: a Canvas redraws in steps, so at the level meter's rate
        // the bars jumped; frames interpolate between samples.
        HStack(spacing: 2) {
            ForEach(0..<barCount, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1.5).fill(GS.Palette.text1)
                    .frame(width: 3, height: height(for: i))
            }
        }
        .frame(width: CGFloat(barCount) * 5 - 2, height: 22)
        .animation(.linear(duration: 0.06), value: samples)
        .accessibilityHidden(true)
    }

    private func height(for i: Int) -> CGFloat {
        let index = samples.count - barCount + i
        let level = index >= 0 && index < samples.count ? CGFloat(samples[index]) : 0
        let centre = 1 - abs(CGFloat(i) - CGFloat(barCount) / 2) / (CGFloat(barCount) / 2)
        let amplitude = (reduceMotion ? 0.35 : 1) * pow(level, 0.7) * (0.45 + 0.55 * centre)
        return max(3, min(22, amplitude * 42 + 3))
    }
}

// MARK: - Cards

private struct HandoffCard: View {
    let coordinator: RecordingCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: GS.Space.m) {
            HStack(spacing: 10) {
                countdown
                Text("Handing this to an agent").font(GS.Typeface.title).foregroundStyle(GS.Palette.text1)
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("You said").font(GS.Typeface.caption).foregroundStyle(GS.Palette.text3)
                Text(coordinator.handoffTask ?? "")
                    .font(.system(size: 14))
                    .foregroundStyle(GS.Palette.text1)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(GS.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: GS.Radius.inner, style: .continuous).fill(GS.Palette.raise))
            HStack(spacing: GS.Space.l) {
                KeyHint(key: "⌘↩", action: "Type it instead")
                Spacer(minLength: 0)
                KeyHint(key: "esc", action: "Cancel")
            }
        }
        .padding(GS.Space.l)
        .frame(width: 420)
    }

    /// Fills over the handoff window. The number beside it is the honest version of
    /// the same thing for anyone who can't judge an arc.
    private var countdown: some View {
        TimelineView(.animation) { timeline in
            let delay = max(0.001, coordinator.settings.agentHandoffDelay)
            let elapsed = coordinator.handoffStartedAt.map { timeline.date.timeIntervalSince($0) } ?? 0
            let progress = min(1, max(0, elapsed / delay))
            HStack(spacing: 8) {
                ZStack {
                    Circle().stroke(GS.Palette.raise2, lineWidth: 2.25)
                    Circle().trim(from: 0, to: progress)
                        .stroke(GS.Palette.text1, style: .init(lineWidth: 2.25, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 20, height: 20)
            }
            .accessibilityLabel("Starting in \(String(format: "%.1f", max(0, delay - elapsed))) seconds")
        }
    }
}

private struct AnswerCard: View {
    let coordinator: RecordingCoordinator

    /// Something is being recorded or processed on top of the answer on screen.
    private var followUp: Bool {
        switch coordinator.state {
        case .recording(_, true), .awaitingLockTap, .processing: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: GS.Space.m) {
            header
            if coordinator.answerText.isEmpty {
                HStack(spacing: 10) { ThinkingDots(); Text("Thinking").font(GS.Typeface.body).foregroundStyle(GS.Palette.text2) }
            } else {
                CappedScroll(maxHeight: 320) {
                    MarkdownText(source: coordinator.answerText, size: 14.5)
                        .foregroundStyle(GS.Palette.text1.opacity(followUp ? 0.45 : 1))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !followUp && coordinator.state == .answerPresented {
                HStack(spacing: GS.Space.l) {
                    KeyHint(key: "⌘C", action: "Copy")
                    KeyHint(key: "⌘↩", action: "Insert")
                    Spacer(minLength: 0)
                    KeyHint(key: "esc", action: "Close")
                }
                .transition(.opacity)
            }
            if !coordinator.talkHistory.isEmpty { history }
        }
        .padding(GS.Space.l)
        .frame(width: 420)
        .animation(GS.Motion.fade, value: followUp)
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let jpeg = coordinator.talkContext.screenshotJPEG, coordinator.talkContext.isCircledRegion,
               let image = NSImage(data: jpeg) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white.opacity(0.1)))
                    .accessibilityLabel("Circled region")
            }
            if followUp {
                Group {
                    if case .recording = coordinator.state { Waveform(samples: coordinator.levelHistory, barCount: 14) } else { ThinkingDots() }
                }
                // Only a circle makes a press over an answer a question; without one
                // it's dictation and will be typed, so it isn't called a follow-up.
                Text(coordinator.mode == .talk ? "Following up"
                     : coordinator.state.isRecording ? "Listening" : "Typing")
                    .font(GS.Typeface.body).foregroundStyle(GS.Palette.text2)
                    .contentTransition(.opacity)
            } else {
                Text("“\(coordinator.question)”")
                    .font(GS.Typeface.body)
                    .foregroundStyle(GS.Palette.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: GS.Space.s) {
            Rectangle().fill(GS.Palette.hairline).frame(height: 1)
            ForEach(Array(coordinator.talkHistory.enumerated()), id: \.offset) { _, turn in
                Text(turn.role == .user ? "You: " + turn.text : turn.text)
                    .font(GS.Typeface.caption)
                    .foregroundStyle(turn.role == .user ? GS.Palette.text2 : GS.Palette.text3)
                    .lineLimit(2)
            }
        }
    }
}
