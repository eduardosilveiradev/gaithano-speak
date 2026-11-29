import Foundation

/// One agent run, as the dock draws it.
public struct AgentRun: Identifiable, Equatable, Sendable {
    public let id: String
    public var transcript: AgentTranscript
    public let startedAt: Date

    public init(id: String, transcript: AgentTranscript, startedAt: Date) {
        self.id = id
        self.transcript = transcript
        self.startedAt = startedAt
    }
}

/// Every agent the user has started, oldest first. Pure bookkeeping, so the rules that
/// matter — the cap, which approval the keyboard answers, what "dismiss" may remove —
/// are tested here rather than living in whichever view happens to read them.
public struct AgentRoster: Equatable, Sendable {
    /// Each run is a `claude` process plus its share of three MCP servers. Past three
    /// the user can no longer follow what is acting on their machine either.
    public static let maxConcurrent = 3

    public private(set) var runs: [AgentRun] = []

    public init() {}

    public var activeCount: Int { runs.filter { $0.transcript.phase.isActive }.count }
    public var canStart: Bool { activeCount < Self.maxConcurrent }
    public var isEmpty: Bool { runs.isEmpty }

    public func run(_ id: String) -> AgentRun? { runs.first { $0.id == id } }

    /// Add a run. False — and nothing added — when the cap is reached; the caller owns
    /// telling the user, and keeping their words.
    @discardableResult
    public mutating func start(id: String, request: String, at date: Date = Date()) -> Bool {
        guard canStart, run(id) == nil else { return false }
        var transcript = AgentTranscript()
        transcript.apply(.requestStarted(request))
        runs.append(AgentRun(id: id, transcript: transcript, startedAt: date))
        return true
    }

    /// Fold an event into one run. Events for a run that was dismissed are dropped: a
    /// late line from a killed process must not bring a row back.
    public mutating func apply(_ event: AgentEvent, to id: String) {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
        runs[index].transcript.apply(event)
    }

    /// Remove a finished run. An active one is refused — it has to be stopped first, so
    /// a stray click can't hide something that is still acting.
    @discardableResult
    public mutating func dismiss(_ id: String) -> Bool {
        guard let index = runs.firstIndex(where: { $0.id == id }),
              !runs[index].transcript.phase.isActive else { return false }
        runs.remove(at: index)
        return true
    }

    /// The oldest approval anywhere — what draws attention to the dock.
    public var nextApproval: (runID: String, request: AgentApprovalRequest)? {
        for run in runs {
            if let request = run.transcript.pendingApproval { return (run.id, request) }
        }
        return nil
    }

    /// The run the open dock shows in full: the one the user picked, else the one that
    /// has waited longest for them, else the newest.
    public func shownRun(selected: String?) -> AgentRun? {
        if let selected, let run = run(selected) { return run }
        if let waiting = nextApproval { return run(waiting.runID) }
        return runs.last
    }

    /// The approval Y / N / A answer: the shown run's, and only that. Answering a
    /// different run's prompt than the one on screen would approve an action the user
    /// isn't looking at.
    public func keyboardApproval(selected: String?) -> AgentApprovalRequest? {
        shownRun(selected: selected)?.transcript.pendingApproval
    }

    public struct Summary: Equatable, Sendable {
        public var working = 0
        public var waiting = 0
        public var finished = 0
        public var failed = 0
    }

    /// Counts for the collapsed dock chip.
    public var summary: Summary {
        var s = Summary()
        for run in runs {
            switch run.transcript.phase {
            case .awaitingApproval: s.waiting += 1
            case .finished: s.finished += 1
            case .failed, .cancelled: s.failed += 1
            case .idle: break
            default: s.working += 1
            }
        }
        return s
    }
}

/// Who may drive the shared screen and browser.
///
/// Two agents clicking on one desktop steal focus from each other, and the Playwright
/// server keeps one current page for every caller — so a run takes the lease at its
/// first macOS or Chrome call and keeps it until the run ends. Per call would let run B
/// click into the window run A just focused and was about to type into. Smart-home and
/// control calls need no lease and stay parallel.
public struct ScreenLease: Equatable, Sendable {
    public private(set) var holder: String?
    public private(set) var queue: [String] = []

    public init() {}

    public static func isRequired(for server: MCPServerID) -> Bool {
        server == .macos || server == .chrome
    }

    /// True when `run` holds the lease after this call; false when it is queued.
    public mutating func acquire(_ run: String) -> Bool {
        if holder == nil || holder == run {
            holder = run
            return true
        }
        if !queue.contains(run) { queue.append(run) }
        return false
    }

    /// Drop `run` from the lease and the queue. Returns the run that was just granted
    /// the lease, if handing it on happened.
    public mutating func release(_ run: String) -> String? {
        queue.removeAll { $0 == run }
        guard holder == run else { return nil }
        holder = queue.isEmpty ? nil : queue.removeFirst()
        return holder
    }
}
