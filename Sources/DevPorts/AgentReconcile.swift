import Darwin
import Foundation

/// Corrects states the hooks leave stale.
///
/// No hook fires when you reject a permission prompt or press Esc, and an approved long command
/// sends `PostToolUse` only when it ends. So "Needs you" and "Working" can stick. This checks
/// what the agent process is actually doing:
///
/// * Claude Code keeps `~/.claude/sessions/<pid>.json` with a `status` derived from its UI:
///   `busy` (turn running), `waiting` (a dialog is open, `waitingFor` says which), `idle`.
///   The format is undocumented, so it only corrects the hook state, never replaces it.
/// * Codex runs an approved command from its shared background service, in the session's
///   folder. A process started there after the prompt means the prompt was approved.
enum AgentReconcile {
    struct ClaudeStatus {
        let status: String
        let waitingFor: String?
        let updatedAt: Date
    }

    /// Signals newer than the state by less than this are ignored: the hook and the status file
    /// are written around the same moment, in no fixed order.
    static let skew: TimeInterval = 1
    /// How long `idle` must hold before a "Needs you" is dropped (you rejected the prompt).
    static let idleAfterPrompt: TimeInterval = 3
    /// How long `idle` must hold before a "Working" is dropped. Longer than the gap between the
    /// status change and the Stop hook, so a normal turn end still goes through the hook and notifies.
    static let idleAfterWork: TimeInterval = 10

    /// The corrected session, or nil when the hook state stands.
    static func correct(_ s: AgentSession, now: Date, claude: ClaudeStatus?, newestCommand: Date?) -> AgentSession? {
        var fixed = s
        switch s.agent {
        case .claude:
            guard let c = claude, c.updatedAt.timeIntervalSince(s.stateSince) > skew else { return nil }
            let held = now.timeIntervalSince(c.updatedAt)
            switch (s.state, c.status) {
            case (.needsInput, "busy"):
                fixed.state = .working
                fixed.message = nil
            case (.needsInput, "idle") where held >= idleAfterPrompt,
                 (.working, "idle") where held >= idleAfterWork:
                fixed.state = .ready
                fixed.message = nil
            case (.working, "waiting") where held >= idleAfterPrompt,
                 (.idle, "waiting") where held >= idleAfterPrompt,
                 (.ready, "waiting") where held >= idleAfterPrompt:
                fixed.state = .needsInput
                fixed.message = waitingMessage(c.waitingFor)
            default:
                return nil
            }
            fixed.stateSince = c.updatedAt
        case .codex:
            guard s.state == .needsInput, let started = newestCommand,
                  started.timeIntervalSince(s.stateSince) > skew else { return nil }
            fixed.state = .working
            fixed.message = nil
            fixed.stateSince = started
        }
        fixed.updatedAt = now
        return fixed
    }

    private static func waitingMessage(_ waitingFor: String?) -> String {
        switch waitingFor {
        case "permission prompt", "sandbox request", "worker request": return "Needs your permission"
        case "input needed": return "Has a question for you"
        case "goal proposal": return "Has a proposal for you"
        default: return "Waiting for you"
        }
    }

    // MARK: Signals

    /// Claude Code's own status for the process, if it publishes one.
    static func claudeStatus(pid: Int32) -> ClaudeStatus? {
        let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/sessions/\(pid).json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = json["status"] as? String,
              let ms = (json["statusUpdatedAt"] as? NSNumber)?.doubleValue else { return nil }
        return ClaudeStatus(status: status, waitingFor: json["waitingFor"] as? String,
                            updatedAt: Date(timeIntervalSince1970: ms / 1000))
    }
}
