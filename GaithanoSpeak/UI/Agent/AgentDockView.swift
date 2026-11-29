import SwiftUI
import SpeakCore

/// Whether the dock is open, and which run it is showing. Hover is read by polling the
/// pointer rather than by `.onHover`: while collapsed the window ignores the mouse
/// entirely (so it never eats a click meant for the app beneath), and a window that
/// ignores the mouse gets no hover events either.
@MainActor
@Observable
final class DockState {
    var expanded = false
    var selectedID: String?
    /// The visible surface, in the dock window's own top-left coordinates.
    var contentRect: CGRect = .zero
}

/// The bottom-right corner where agents work while the user carries on dictating.
/// Collapsed it is one line of status; hovered, it opens into every run with its steps.
struct AgentDockView: View {
    let fleet: AgentFleet
    let dock: DockState
    var onCopy: (String) -> Void
    var onInsert: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var roster: AgentRoster { fleet.roster }

    /// The run the open dock shows in full: whatever the user picked, else the one
    /// waiting on them, else the newest.
    private var selected: AgentRun? { roster.shownRun(selected: dock.selectedID) }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if !roster.isEmpty {
                MorphSurface(key: dock.expanded, alignment: .bottomTrailing) {
                    if dock.expanded { expanded } else { chip }
                }
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { dock.contentRect = $0 }
                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .bottomTrailing)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 18)
        .padding(.bottom, 22)
        .animation(reduceMotion ? GS.Motion.reduced : GS.Motion.grow, value: roster.isEmpty)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Collapsed

    private var chip: some View {
        let summary = roster.summary
        return HStack(spacing: 8) {
            HStack(spacing: -3) {
                ForEach(roster.runs) { run in
                    Circle()
                        .fill(DockStyle.tint(run.transcript.phase))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.8), lineWidth: 2).padding(-2))
                }
            }
            Text(DockStyle.summary(summary))
                .font(GS.Typeface.bodyMedium)
                .foregroundStyle(summary.waiting > 0 ? GS.Palette.attention : GS.Palette.text1)
                .contentTransition(.opacity)
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(height: 36)
        .animation(GS.Motion.fade, value: summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Agents: \(DockStyle.summary(summary))")
    }

    // MARK: Expanded

    private var expanded: some View {
        VStack(alignment: .leading, spacing: GS.Space.s) {
            HStack {
                Text("Agents").font(GS.Typeface.title).foregroundStyle(GS.Palette.text1)
                Spacer()
                Text(DockStyle.summary(roster.summary)).font(GS.Typeface.caption).foregroundStyle(GS.Palette.text3)
            }
            .padding(.horizontal, 4)
            CappedScroll(maxHeight: 520) {
                VStack(spacing: 4) {
                    ForEach(roster.runs.reversed()) { run in
                        RunCard(run: run,
                                isSelected: run.id == selected?.id,
                                fleet: fleet,
                                onSelect: { dock.selectedID = run.id },
                                onCopy: onCopy,
                                onInsert: onInsert)
                    }
                }
            }
        }
        .padding(GS.Space.m)
        .frame(width: 380)
    }
}

// MARK: - One run

private struct RunCard: View {
    let run: AgentRun
    let isSelected: Bool
    let fleet: AgentFleet
    var onSelect: () -> Void
    var onCopy: (String) -> Void
    var onInsert: (String) -> Void

    private var t: AgentTranscript { run.transcript }
    /// A finished run's steps fold away behind one row; the result is what matters now.
    @State private var stepsOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onSelect) { header }
                .buttonStyle(.plain)
            if isSelected {
                detail
                    .padding(.horizontal, 6)
                    .padding(.bottom, GS.Space.s)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(RoundedRectangle(cornerRadius: GS.Radius.inner, style: .continuous)
            .fill(isSelected ? GS.Palette.raise : .clear))
        .animation(GS.Motion.grow, value: isSelected)
    }

    private var header: some View {
        HStack(spacing: 10) {
            StatusDot(phase: t.phase)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.request)
                    .font(GS.Typeface.bodyMedium)
                    .foregroundStyle(GS.Palette.text1)
                    .lineLimit(1)
                Text(DockStyle.activity(t))
                    .font(GS.Typeface.caption)
                    .foregroundStyle(t.pendingApproval != nil ? GS.Palette.attention : GS.Palette.text2)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(GS.Motion.fade, value: DockStyle.activity(t))
            }
            Spacer(minLength: 6)
            TimelineView(.periodic(from: run.startedAt, by: 1)) { context in
                Text(DockStyle.elapsed(from: run.startedAt, to: t.phase.isActive ? context.date : nil))
                    .font(GS.Typeface.meta)
                    .monospacedDigit()
                    .foregroundStyle(GS.Palette.text3)
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(isSelected ? "" : "Shows this agent's steps")
    }

    @ViewBuilder private var detail: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let notice = t.escalationNotice {
                Label(notice, systemImage: "arrow.up.circle")
                    .font(GS.Typeface.caption).foregroundStyle(GS.Palette.text2)
                    .padding(.vertical, 4)
            }
            if t.allowAllForRun {
                Label("Allow all is on: nothing else in this request will ask", systemImage: "lock.open")
                    .font(GS.Typeface.caption).foregroundStyle(GS.Palette.attention)
                    .padding(.vertical, 4)
            }
            if t.phase.isActive {
                steps
            } else if !t.steps.isEmpty {
                Button {
                    withAnimation(reduceMotion ? GS.Motion.reduced : GS.Motion.grow) { stepsOpen.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(stepsOpen ? 90 : 0))
                        Text(t.steps.count == 1 ? "1 step" : "\(t.steps.count) steps")
                            .font(GS.Typeface.caption)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(GS.Palette.text2)
                    .padding(.leading, 4)
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(stepsOpen ? "Hide steps" : "Show \(t.steps.count) steps")
                if stepsOpen {
                    steps.transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            if case let .failed(reason) = t.phase {
                VStack(alignment: .leading, spacing: 4) {
                    Text(reason).font(GS.Typeface.caption).foregroundStyle(GS.Palette.failure)
                    Text(AgentFailureRecovery.action(for: reason)).font(GS.Typeface.caption).foregroundStyle(GS.Palette.text2)
                }
                .padding(.vertical, 6)
            }
            if t.phase == .cancelled {
                Text(AgentPanelCopy.cancelled(hasInterruptedStep: t.steps.contains { $0.status == .interrupted }))
                    .font(GS.Typeface.caption).foregroundStyle(GS.Palette.text2)
                    .padding(.vertical, 6)
            }
            if !t.response.isEmpty, t.phase == .finished { result }
            footer
        }
        .animation(GS.Motion.grow, value: t.steps.count)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var steps: some View {
        ForEach(t.steps) { step in
            StepLine(step: step,
                     approval: t.pendingApproval?.call.id == step.call?.id ? t.pendingApproval : nil,
                     decision: decision(for: step),
                     fleet: fleet)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    /// The answer, set apart from the progress above it: larger type on its own surface.
    private var result: some View {
        VStack(alignment: .leading, spacing: GS.Space.s) {
            Text("Result").font(GS.Typeface.caption).foregroundStyle(GS.Palette.text3)
            MarkdownText(source: t.response, size: 14)
                .foregroundStyle(GS.Palette.text1)
            HStack(spacing: 6) {
                Button("Copy") { onCopy(t.response) }.buttonStyle(PressableStyle())
                Button("Insert") { onInsert(t.response) }.buttonStyle(PressableStyle())
            }
        }
        .padding(GS.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: GS.Radius.inner, style: .continuous)
            .fill(GS.Palette.raise2))
        .padding(.top, 6)
        .transition(.opacity.combined(with: .offset(y: 8)))
    }

    private var footer: some View {
        HStack {
            Text(t.model.displayName).font(GS.Typeface.caption).foregroundStyle(GS.Palette.text3)
            Spacer()
            if t.phase.isActive {
                Button("Stop") { fleet.stop(run.id) }
                    .buttonStyle(PressableStyle())
                    .foregroundStyle(GS.Palette.failure)
            } else {
                Button("Dismiss") { fleet.dismiss(run.id) }
                    .buttonStyle(PressableStyle())
            }
        }
        .padding(.top, GS.Space.s)
    }

    private func decision(for step: AgentStep) -> ApprovalDecision? {
        guard let call = step.call else { return nil }
        return t.decisions["approval-\(call.id)"]
    }
}

// MARK: - One step

private struct StepLine: View {
    let step: AgentStep
    let approval: AgentApprovalRequest?
    let decision: ApprovalDecision?
    let fleet: AgentFleet

    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                icon.frame(width: 18, height: 18)
                Text(DockStyle.title(step))
                    .font(approval != nil ? GS.Typeface.bodyMedium : GS.Typeface.body)
                    .foregroundStyle(titleColor)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let meta = meta {
                    Text(meta).font(GS.Typeface.caption).foregroundStyle(GS.Palette.text3).lineLimit(1)
                }
                if hasDetails {
                    Button { open.toggle() } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(GS.Palette.text3)
                    .accessibilityLabel(open ? "Hide details" : "Show details")
                }
            }
            .frame(minHeight: 32)
            if open { details.transition(.opacity) }
            if let approval { ApprovalInline(request: approval, fleet: fleet).transition(.opacity) }
            if step.status == .interrupted {
                Text(AgentStatusStyle.interruptedExplanation)
                    .font(GS.Typeface.caption).foregroundStyle(GS.Palette.attention)
                    .padding(.leading, 28).padding(.bottom, 6)
            }
        }
        .padding(.horizontal, approval != nil ? 8 : 0)
        .background(RoundedRectangle(cornerRadius: GS.Radius.inner, style: .continuous)
            .fill(approval != nil ? GS.Palette.attention.opacity(0.12) : .clear))
        .animation(GS.Motion.grow, value: open)
        .animation(GS.Motion.grow, value: approval != nil)
    }

    @ViewBuilder private var icon: some View {
        Group {
            switch step.status {
            case .running: ProgressView().controlSize(.mini).tint(GS.Palette.text1)
            case .planned where step.result == "Waiting for the screen":
                Image(systemName: "hourglass").foregroundStyle(GS.Palette.text3)
            default:
                Image(systemName: AgentStatusStyle.symbol(approval != nil ? .awaitingApproval : step.status))
                    .foregroundStyle(AgentStatusStyle.tint(approval != nil ? .awaitingApproval : step.status))
            }
        }
        .font(.system(size: 14))
        .contentTransition(.symbolEffect(.replace))
        .transition(.opacity.combined(with: .scale(scale: 0.25)))
        .id(step.status)
    }

    private var titleColor: Color {
        switch step.status {
        case .failed: return GS.Palette.failure
        case .completed, .cancelled, .denied: return GS.Palette.text2
        default: return GS.Palette.text1
        }
    }

    private var meta: String? {
        if approval != nil { return nil }
        if let decision { return AgentStepFormat.decisionCaption(decision) }
        switch step.status {
        case .failed, .denied, .interrupted, .cancelled: return AgentStatusStyle.label(step.status)
        case .planned: return step.result
        default: return nil
        }
    }

    private var hasDetails: Bool { step.call != nil || (step.result?.isEmpty == false && step.status != .planned) }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let call = step.call {
                Text("\(call.server.displayName) · \(call.tool)").foregroundStyle(GS.Palette.text2)
                ForEach(AgentStepFormat.arguments(call.arguments), id: \.key) { pair in
                    Text("\(pair.key): \(pair.value)").foregroundStyle(GS.Palette.text3)
                }
            }
            if let result = step.result, !result.isEmpty, step.status != .planned {
                Text("→ " + AgentStepFormat.truncate(result, to: 240)).foregroundStyle(GS.Palette.text2)
            }
            if let shot = step.screenshot { AgentScreenshotThumbnail(screenshot: shot) }
        }
        .font(GS.Typeface.meta)
        .textSelection(.enabled)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(GS.Palette.raise))
        .padding(.leading, 28)
        .padding(.bottom, 6)
    }
}

/// The approval, inside the step it would let happen.
private struct ApprovalInline: View {
    let request: AgentApprovalRequest
    let fleet: AgentFleet

    var body: some View {
        VStack(alignment: .leading, spacing: GS.Space.s) {
            Text(request.reason)
                .font(GS.Typeface.body)
                .foregroundStyle(GS.Palette.text1)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button { fleet.resolve(approvalID: request.id, decision: .allow) } label: {
                    HStack(spacing: 6) { Text("Allow"); keyHint("Y") }
                }
                .buttonStyle(PressableStyle(prominent: true))
                Button { fleet.resolve(approvalID: request.id, decision: .deny) } label: {
                    HStack(spacing: 6) { Text("Deny"); keyHint("N") }
                }
                .buttonStyle(PressableStyle())
                Spacer(minLength: 0)
                Button { fleet.resolve(approvalID: request.id, decision: .allowAll) } label: {
                    HStack(spacing: 6) { Text("Allow all"); keyHint("A") }
                }
                .buttonStyle(.plain)
                .font(GS.Typeface.caption)
                .foregroundStyle(GS.Palette.text2)
                .help("Runs every remaining action in this request without asking, including purchases, deleting data and unlocking doors. Ends with this request.")
            }
        }
        .padding(.leading, 28)
        .padding(.bottom, 10)
    }

    private func keyHint(_ key: String) -> some View {
        Text(key).font(.system(size: 10, weight: .semibold)).opacity(0.55)
    }
}

private struct StatusDot: View {
    let phase: AgentPhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || !phase.isActive || phase == .awaitingApproval)) { context in
            let pulse = phase.isActive && !reduceMotion
                ? (sin(context.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.4) + 1) / 2 : 0
            Circle()
                .fill(DockStyle.tint(phase))
                .frame(width: 8, height: 8)
                .background(Circle().fill(DockStyle.tint(phase).opacity(0.18)).frame(width: 14 + 4 * pulse, height: 14 + 4 * pulse))
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}

// MARK: - Copy and color

enum DockStyle {
    static func tint(_ phase: AgentPhase) -> Color {
        switch phase {
        case .awaitingApproval: return GS.Palette.attention
        case .finished: return GS.Palette.success
        case .failed: return GS.Palette.failure
        case .cancelled, .idle: return GS.Palette.text3
        default: return GS.Palette.text1
        }
    }

    static func summary(_ s: AgentRoster.Summary) -> String {
        if s.waiting > 0 { return "\(s.waiting) needs you" }
        if s.working > 0 && s.finished == 0 && s.failed == 0 {
            return s.working == 1 ? "1 agent working" : "\(s.working) agents working"
        }
        var parts: [String] = []
        if s.working > 0 { parts.append("\(s.working) working") }
        if s.finished > 0 { parts.append("\(s.finished) done") }
        if s.failed > 0 { parts.append("\(s.failed) stopped") }
        return parts.isEmpty ? "Agents" : parts.joined(separator: " · ")
    }

    /// One line on what a run is doing right now.
    static func activity(_ t: AgentTranscript) -> String {
        if let approval = t.pendingApproval { return "Wants to " + title(call: approval.call).lowercasedFirst }
        switch t.phase {
        case .finished: return "Done"
        case .failed: return "Stopped"
        case .cancelled: return "Cancelled"
        default:
            if let current = t.steps.last(where: { $0.status == .running || $0.status == .planned }) {
                return title(current)
            }
            return t.phase == .responding ? "Writing the answer" : "Thinking"
        }
    }

    static func title(_ step: AgentStep) -> String {
        if let call = step.call { return title(call: call) }
        return step.note ?? AgentStatusStyle.label(step.status).capitalizedFirst
    }

    /// "Click “Send”" rather than `browser_click`. The tool and its server stay one
    /// disclosure away; this is the line someone glancing at the corner reads.
    static func title(call: AgentToolCall) -> String {
        let verbs: [String: String] = [
            "click": "Click", "browser_click": "Click", "double_click": "Double-click",
            "type_text": "Type", "browser_type": "Type", "press_key": "Press", "browser_press_key": "Press",
            "browser_navigate": "Go to", "open_app": "Open", "quit_app": "Quit", "focus_app": "Switch to",
            "send_device_command": "Control", "run_scene": "Run scene", "list_devices": "List devices",
            "screenshot": "Look at the screen", "browser_snapshot": "Read the page",
            "view_selection": "Look at the circled region", "escalate_model": "Switch to a stronger model",
        ]
        let verb = verbs[call.tool] ?? call.tool
            .replacingOccurrences(of: "browser_", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .capitalizedFirst
        guard let target = call.target, !target.isEmpty else { return verb }
        return "\(verb) “\(AgentStepFormat.truncate(target, to: 40))”"
    }

    static func elapsed(from start: Date, to end: Date?) -> String {
        let seconds = Int((end ?? start).timeIntervalSince(start))
        guard end != nil else { return "" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
