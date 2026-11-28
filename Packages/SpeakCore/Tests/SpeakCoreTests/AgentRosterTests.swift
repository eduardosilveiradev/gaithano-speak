import Testing
import Foundation
@testable import SpeakCore

@Suite("Agent roster")
struct AgentRosterTests {

    @Test("Runs start up to the cap, and the cap counts only active runs")
    func cap() {
        var roster = AgentRoster()
        for i in 0..<AgentRoster.maxConcurrent {
            let started = roster.start(id: "r\(i)", request: "task \(i)")
            #expect(started)
        }
        let extraStarted = roster.start(id: "extra", request: "one too many")
        #expect(!extraStarted)
        #expect(roster.run("extra") == nil)

        roster.apply(.responseFinished("done"), to: "r0")
        let startedAfterFinish = roster.start(id: "r3", request: "fits now")
        #expect(startedAfterFinish)
    }

    @Test("An active run can't be dismissed; a finished one can")
    func dismissOnlyFinished() {
        var roster = AgentRoster()
        roster.start(id: "a", request: "open safari")
        let dismissedWhileActive = roster.dismiss("a")
        #expect(!dismissedWhileActive)
        roster.apply(.cancelled, to: "a")
        let dismissedWhenDone = roster.dismiss("a")
        #expect(dismissedWhenDone)
        #expect(roster.isEmpty)
    }

    @Test("Events for a dismissed run don't bring it back")
    func lateEventsDropped() {
        var roster = AgentRoster()
        roster.start(id: "a", request: "x")
        roster.apply(.failed("boom"), to: "a")
        roster.dismiss("a")
        roster.apply(.phase(.acting), to: "a")
        #expect(roster.isEmpty)
    }

    private func approval(_ id: String) -> AgentApprovalRequest {
        AgentApprovalRequest(id: id,
                             call: AgentToolCall(id: id, server: .chrome, tool: "browser_click", arguments: [:]),
                             category: .unknown,
                             reason: "test")
    }

    @Test("The keyboard answers the approval that has waited longest")
    func oldestApprovalFirst() {
        var roster = AgentRoster()
        roster.start(id: "a", request: "first")
        roster.start(id: "b", request: "second")
        roster.apply(.approvalRequested(approval("b-1")), to: "b")
        roster.apply(.approvalRequested(approval("a-1")), to: "a")
        #expect(roster.nextApproval?.runID == "a")
        roster.apply(.approvalResolved(id: "a-1", decision: .allow), to: "a")
        #expect(roster.nextApproval?.runID == "b")
    }

    /// Two runs waiting, the user looking at the newer one: Y must not approve the
    /// older one's action, which isn't on screen.
    @Test("Keys answer the approval on screen, not the oldest one")
    func keysFollowTheShownRun() {
        var roster = AgentRoster()
        roster.start(id: "a", request: "first")
        roster.start(id: "b", request: "second")
        roster.apply(.approvalRequested(approval("a-1")), to: "a")
        roster.apply(.approvalRequested(approval("b-1")), to: "b")
        #expect(roster.keyboardApproval(selected: "b")?.id == "b-1")
        #expect(roster.keyboardApproval(selected: nil)?.id == "a-1")
        roster.start(id: "c", request: "third")
        #expect(roster.keyboardApproval(selected: "c") == nil)
    }

    @Test("The summary counts each run once")
    func summary() {
        var roster = AgentRoster()
        roster.start(id: "a", request: "x")
        roster.start(id: "b", request: "y")
        roster.start(id: "c", request: "z")
        roster.apply(.approvalRequested(approval("b-1")), to: "b")
        roster.apply(.responseFinished("ok"), to: "c")
        #expect(roster.summary == .init(working: 1, waiting: 1, finished: 1, failed: 0))
    }
}

@Suite("Screen lease")
struct ScreenLeaseTests {

    @Test("Only desktop and browser calls need the lease")
    func whoNeedsIt() {
        #expect(ScreenLease.isRequired(for: .macos))
        #expect(ScreenLease.isRequired(for: .chrome))
        #expect(!ScreenLease.isRequired(for: .smartthings))
        #expect(!ScreenLease.isRequired(for: .control))
    }

    @Test("The holder keeps it across calls; others queue in order")
    func queueing() {
        var lease = ScreenLease()
        let first = lease.acquire("a")
        #expect(first)
        let again = lease.acquire("a")
        #expect(again)
        let second = lease.acquire("b")
        #expect(!second)
        let third = lease.acquire("c")
        #expect(!third)
        let secondAgain = lease.acquire("b")
        #expect(!secondAgain)
        #expect(lease.queue == ["b", "c"])

        let handedOn = lease.release("a")
        #expect(handedOn == "b")
        #expect(lease.holder == "b")
        #expect(lease.queue == ["c"])
    }

    @Test("A queued run that ends leaves the queue without being granted anything")
    func queuedRunEnds() {
        var lease = ScreenLease()
        lease.acquire("a")
        lease.acquire("b")
        let releasedQueued = lease.release("b")
        #expect(releasedQueued == nil)
        #expect(lease.holder == "a")
        #expect(lease.queue.isEmpty)
        let releasedHolder = lease.release("a")
        #expect(releasedHolder == nil)
        #expect(lease.holder == nil)
    }
}

@Suite("Lasso region")
struct LassoTests {
    @Test("A stroke becomes its padded bounding box")
    func paddedBox() {
        let r = Lasso.region(for: [CGPoint(x: 100, y: 100), CGPoint(x: 160, y: 140), CGPoint(x: 120, y: 180)])
        #expect(r == CGRect(x: 84, y: 84, width: 92, height: 112))
    }

    @Test("A slipped click is not a region")
    func tinyStrokeIgnored() {
        #expect(Lasso.region(for: [CGPoint(x: 10, y: 10), CGPoint(x: 14, y: 12)]) == nil)
        #expect(Lasso.region(for: [CGPoint(x: 10, y: 10)]) == nil)
        #expect(Lasso.region(for: []) == nil)
    }
}

@Suite("Circle-to-ask prompts")
struct RegionPromptTests {
    @Test("A circled region gets its own note, and the handoff note only when offered")
    func regionNote() {
        let ctx = TalkContext(screenshotJPEG: Data([1]), isCircledRegion: true)
        let prompt = TalkPromptBuilder.systemPrompt(for: ctx)
        #expect(prompt.contains("circled"))
        #expect(!prompt.contains(AgentHandoff.toolName))
        #expect(TalkPromptBuilder.systemPrompt(for: ctx, offerHandoff: true).contains(AgentHandoff.toolName))
    }

    @Test("Reading the circled region needs no approval")
    func viewSelectionIsAutomatic() {
        #expect(AgentToolAllowlist.isAllowed("mcp__control__view_selection"))
        let call = AgentToolCall(id: "v", server: .control, tool: "view_selection")
        #expect(ActionRiskPolicy.classify(call) == nil)
    }
}
