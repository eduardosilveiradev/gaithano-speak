import Foundation
import Observation
import SpeakCore

/// Every agent run, side by side, and nothing to do with dictation.
///
/// A run is started by a handoff and from then on lives here: its own `claude`
/// process, its own transcript, its own approvals. The dictation reducer never waits on
/// one, so the hotkey is free the moment a run starts — which is the whole point of
/// running agents in a corner rather than in a panel that takes the screen.
@MainActor
@Observable
final class AgentFleet {

    /// What the dock draws. Folded from each runtime's events in one place.
    private(set) var roster = AgentRoster()

    /// Only the runtime is per run. The proxy and its MCP servers are shared: they are
    /// three subprocesses, and the proxy already keeps runs apart by id.
    @ObservationIgnored private var runtimes: [String: ClaudeAgentRuntime] = [:]
    @ObservationIgnored private var pumps: [String: Task<Void, Never>] = [:]
    /// Tool calls suspended inside the proxy, by approval id. Each must be resumed
    /// exactly once; every way a run ends answers its own with `.deny`.
    @ObservationIgnored private var approvals: [String: (runID: String, continuation: CheckedContinuation<ApprovalDecision, Never>)] = [:]
    @ObservationIgnored private var proxy: MCPApprovalProxy?
    @ObservationIgnored private var proxyTask: Task<MCPApprovalProxy, Never>?
    @ObservationIgnored private let scratch: AgentScratchStore
    /// The region each run's request was about, if one was circled. Handed out only
    /// through `view_selection`, as image content.
    @ObservationIgnored private var regions: [String: Data] = [:]

    /// Read at the moment a run starts, so a settings change applies to the next one.
    @ObservationIgnored var settings: () -> AppSettings = { .default }
    /// Speak a finished run's answer, if the user asked for speech.
    @ObservationIgnored var speak: (String) -> Void = { _ in }

    init(scratch: AgentScratchStore) {
        self.scratch = scratch
        // Once per launch, not per runtime: with several runtimes alive, a purge in each
        // one's init would delete the working directory of a sibling parked at a prompt.
        ClaudeAgentRuntime.purgeStaleScratch()
    }

    var canStart: Bool { roster.canStart }

    /// Whether any live run holds or wants the screen — the only runs that can move
    /// focus out from under a dictation.
    var hasActiveRun: Bool { roster.activeCount > 0 }

    // MARK: - Runs

    /// Start a run for `task`, the user's own words. The row appears before anything can
    /// fail, so a run that dies during setup is visibly dying rather than silent.
    @discardableResult
    func start(task: String, region: Data? = nil) -> Bool {
        let id = UUID().uuidString
        guard roster.start(id: id, request: task) else { return false }
        regions[id] = region

        let runtime = ClaudeAgentRuntime()
        runtimes[id] = runtime
        let events = runtime.events
        pumps[id] = Task { [weak self] in
            for await event in events { self?.apply(event, to: id) }
        }

        let settings = settings()
        Task {
            let proxy = await self.preparedProxy(settings)
            // Stopped or dismissed while the servers were starting.
            guard let runtime = self.runtimes[id], self.roster.run(id)?.transcript.phase.isActive == true else { return }
            await proxy.beginRun(id: id)
            runtime.configuration = .init(
                executablePath: settings.formatterClaudePath,
                mcpConfigPath: MCPServerConfig.writeProxyConfig(runID: id),
                allowedTools: [MCPServerConfig.allowedToolsArgument],
                stallTimeout: settings.agentStallTimeoutSeconds)
            runtime.start(request: task, note: region == nil ? nil : ClaudeAgentRuntime.circledRegionNote)
        }
        return true
    }

    /// The stop button. Leaves the row up so the user can see what happened.
    func stop(_ id: String) {
        denyPendingApprovals(of: id)
        if let runtime = runtimes[id], runtime.isRunning {
            runtime.cancel()                // emits `.cancelled`; `apply` does the rest
        } else {
            apply(.cancelled, to: id)       // nothing to stop, but the run must still end
        }
    }

    /// Take a finished run off the dock and delete what it left behind.
    func dismiss(_ id: String) {
        guard roster.dismiss(id) else { return }
        tearDown(id)
        if roster.isEmpty { shutDownServers() }
    }

    /// Finished runs that have sat untouched past the conversation window go, the same
    /// 15 minutes a single conversation used to get.
    func expireIdle(now: Date = Date()) {
        for run in roster.runs where !run.transcript.phase.isActive {
            let lastActivity = runtimes[run.id]?.conversation.lastActivityAt ?? run.startedAt
            if now.timeIntervalSince(lastActivity) > AgentConversation.idleTimeout {
                dismiss(run.id)
            }
        }
    }

    // MARK: - Approvals

    /// Answer one prompt. Buttons pass the approval id they were drawn for, so a click
    /// landing just after the run moved on can't answer the next question instead.
    func resolve(approvalID: String, decision: ApprovalDecision) {
        guard let pending = approvals.removeValue(forKey: approvalID) else { return }
        // Resume first: folding the decision without resuming would show the user an
        // answer the suspended call never received.
        pending.continuation.resume(returning: decision)
        apply(.approvalResolved(id: approvalID, decision: decision), to: pending.runID)
    }

    /// Answer the approval that has waited longest — what Y / N / A act on.
    func resolveNext(_ decision: ApprovalDecision) {
        guard let next = roster.nextApproval else { return }
        resolve(approvalID: next.request.id, decision: decision)
    }

    private func denyPendingApprovals(of runID: String) {
        for (id, pending) in approvals where pending.runID == runID {
            approvals[id] = nil
            pending.continuation.resume(returning: .deny)
        }
    }

    // MARK: - Folding

    /// The single door into the roster. What has to happen alongside a fold — ending
    /// the proxy's run, speaking the answer — hangs off here so no call site can skip it.
    private func apply(_ event: AgentEvent, to id: String) {
        roster.apply(event, to: id)
        switch event {
        case let .responseFinished(text):
            endRun(id)
            speak(text)
        case .failed, .cancelled:
            endRun(id)
        default:
            break
        }
    }

    /// Release what the proxy holds for this run: its grant, the screen, and any call
    /// still waiting for either.
    private func endRun(_ id: String) {
        denyPendingApprovals(of: id)
        MCPServerConfig.removeProxyConfig(runID: id)
        guard let proxy else { return }
        Task { await proxy.endRun(id: id) }
    }

    private func tearDown(_ id: String) {
        denyPendingApprovals(of: id)
        pumps.removeValue(forKey: id)?.cancel()
        regions[id] = nil
        if let runtime = runtimes.removeValue(forKey: id) {
            runtime.cancel()
            runtime.reset()
        }
        if let proxy { Task { await proxy.endRun(id: id) } }
    }

    private func shutDownServers() {
        let proxy = self.proxy
        self.proxy = nil
        proxyTask = nil
        let scratch = self.scratch
        Task { await proxy?.shutdown(); await scratch.reset() }
    }

    // MARK: - The proxy

    /// Build the proxy once and connect whatever downstream servers exist. Concurrent
    /// starts share the one launch rather than each spawning three servers.
    ///
    /// `connect` never throws: a server that won't start is one unavailable capability,
    /// not a dead session, which is why a machine without SmartThings still gets
    /// desktop control.
    private func preparedProxy(_ settings: AppSettings) async -> MCPApprovalProxy {
        if let proxy { return proxy }
        if let proxyTask { return await proxyTask.value }
        let task = Task { () -> MCPApprovalProxy in
            let proxy = MCPApprovalProxy(
                gate: self,
                observer: self,
                controlHandler: { [weak self] runID, tool, arguments in
                    guard let self else { return .text("This session has ended.") }
                    if tool == "view_selection" {
                        return await MainActor.run {
                            self.regions[runID].map { .jpeg($0) }
                                ?? .text("The user didn't circle anything for this request.")
                        }
                    }
                    guard tool == AgentModelRouter.escalateTool else {
                        return .text("Escalation unavailable — continue the request yourself.")
                    }
                    let reason: String
                    if case let .string(text)? = arguments["reason"] { reason = text } else { reason = "" }
                    return await MainActor.run {
                        .text(self.runtimes[runID]?.escalationAcknowledgement(callID: tool, reason: reason)
                            ?? "Escalation unavailable — continue the request yourself.")
                    }
                })
            let paths = MCPServerConfig.Paths(macosServer: settings.agentMacOSMCPPath,
                                              smartThingsAdapter: settings.agentSmartThingsMCPPath,
                                              nodeRunner: settings.agentNodeRunnerPath)
            await proxy.connect(MCPServerConfig.launches(paths: paths))
            Task { await proxy.listen(atPath: MCPServerConfig.socketPath) }
            return proxy
        }
        proxyTask = task
        let proxy = await task.value
        self.proxy = proxy
        return proxy
    }
}

// MARK: - The approval gate

extension AgentFleet: AgentApprovalGate {

    /// Suspend the tool call until the user answers.
    ///
    /// The suspension is the enforcement: the downstream server has not been sent
    /// anything yet, so "deny" means the action never happened rather than that it was
    /// undone. There is no timeout on purpose — a prompt that expires into a default
    /// answer is a prompt that eventually answers itself.
    nonisolated func decide(_ request: AgentApprovalRequest, runID: String) async -> ApprovalDecision {
        await withCheckedContinuation { continuation in
            Task { @MainActor in
                // The run ended while this was on its way: nothing is left to approve.
                guard self.roster.run(runID)?.transcript.phase.isActive == true,
                      self.approvals[request.id] == nil else {
                    continuation.resume(returning: .deny)
                    return
                }
                self.approvals[request.id] = (runID, continuation)
                self.apply(.approvalRequested(request), to: runID)
            }
        }
    }
}

// MARK: - Step reporting

extension AgentFleet: AgentProxyObserver {

    /// `nonisolated` because the proxy is an actor calling this synchronously from its
    /// own executor. Hopping here rather than making the proxy await the main actor
    /// keeps a slow SwiftUI render off the path a tool call waits on.
    nonisolated func proxyDidUpdate(runID: String, call: AgentToolCall, status: AgentStepStatus, detail: String?) {
        Task { @MainActor in
            // The step id is the tool call id, which is also the approval id — that
            // shared identity is what lets the dock draw "you denied this" against the
            // step it applied to.
            self.apply(.step(AgentStep(id: call.id, call: call, status: status, result: detail)), to: runID)
        }
    }
}

#if DEBUG
extension AgentFleet {
    /// Seed the dock for `UIRenderHarness`. Debug builds only; no process is started.
    func debugPose(_ roster: AgentRoster) { self.roster = roster }
}
#endif
