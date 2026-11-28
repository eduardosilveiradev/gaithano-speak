import Foundation
import SpeakCore

// MARK: - Copy

enum AgentPanelCopy {

    static func phaseLabel(_ phase: AgentPhase) -> String {
        switch phase {
        case .idle: return "Idle"
        case .listening: return "Listening…"
        case .thinking: return "Thinking…"
        case .acting: return "Working…"
        case .awaitingApproval: return "Needs your approval"
        case .responding: return "Answering…"
        case .finished: return "Done"
        case .failed: return "Stopped"
        case .cancelled: return "Cancelled"
        }
    }

    /// Cancellation says two different things depending on what was in flight, and the
    /// difference is the whole point of `.interrupted`: queued work provably never
    /// started, but a call already on the wire may have landed.
    static func cancelled(hasInterruptedStep: Bool) -> String {
        hasInterruptedStep
            ? "Cancelled. Queued actions never started, but the step marked “outcome unknown” above was already in flight — check it before asking again."
            : "Cancelled. Nothing further ran."
    }
}

/// Turns a failure message into the next thing to do.
///
/// Matching on substrings of a message is crude, and it is still worth it: the
/// alternative the spec explicitly rules out is showing a bare error, and every
/// failure listed under "Failure behavior" has exactly one sensible next move that
/// the user cannot be expected to know. The fallback is deliberately actionable
/// rather than apologetic — an unmatched error still leaves the user needing to know
/// whether anything is still running.
enum AgentFailureRecovery {

    static func action(for reason: String) -> String {
        let text = reason.lowercased()

        if text.contains("claude code") || text.contains("claude cli") || text.contains("`claude`") {
            if text.contains("version") || text.contains("outdated") || text.contains("2.1") {
                return "Update Claude Code — Agent Mode needs 2.1.255 or newer for Fable 5.1. Run `claude update` in Terminal, then ask again."
            }
            if text.contains("auth") || text.contains("login") || text.contains("sign in") {
                return "Sign in to Claude Code: run `claude` in Terminal and complete the login, then ask again."
            }
            return "Install Claude Code, or set its full path in Settings → Agent (`which claude` in Terminal will tell you)."
        }
        if text.contains("chrome") || text.contains("playwright") || text.contains("extension") {
            return "Reconnect the Chrome extension from Settings → Agent. Desktop and SmartThings actions keep working meanwhile."
        }
        if text.contains("smartthings") {
            return "Re-authenticate SmartThings in Settings → Agent. Doing it there rather than asking the agent is deliberate: it has no shell to run the CLI in."
        }
        if text.contains("screen recording") || text.contains("screenshot") || text.contains("capture") {
            return "Grant Screen Recording in System Settings → Privacy & Security, then relaunch. Actions that need to see the screen are paused until then; text-only questions still work."
        }
        if text.contains("accessibility") {
            return "Grant Accessibility in System Settings → Privacy & Security. Without it the agent can't click, type, or read the interface."
        }
        if text.contains("microphone") || text.contains("mic ") {
            return "Grant Microphone access in System Settings → Privacy & Security, then hold left ⌃⌥ again."
        }
        if text.contains("usage limit") || text.contains("rate limit") || text.contains("quota") {
            return "Your Claude plan is out of capacity for now. Wait for the limit to reset, or ask again later — no model is substituted for you mid-run."
        }
        if text.contains("model") && (text.contains("unavailable") || text.contains("not available") || text.contains("access")) {
            return "That model isn't available on your plan. Ask again to start a fresh run on Sonnet; the run won't quietly drop to a lower model on its own."
        }
        if text.contains("mcp") || text.contains("server") || text.contains("disconnect") {
            return "That capability is offline. The others still work — ask again, or restart Gaithano Speak to reconnect it."
        }
        if text.contains("network") || text.contains("offline") || text.contains("connection") || text.contains("timed out") {
            return "Check your connection and ask again. Nothing else from this request will run."
        }
        return "Hold left ⌃⌥ and ask again. Nothing further from the stopped request will run — check any step marked “outcome unknown” above first."
    }
}
