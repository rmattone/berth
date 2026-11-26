import Darwin
import Foundation

/// Which coding agent a session belongs to.
enum AgentKind: String, Codable, Sendable, CaseIterable {
    case claude, codex

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }
}

enum AgentState: String, Codable, Sendable {
    /// Running a turn.
    case working
    /// Blocked on you: a permission prompt, a question, a plan to approve.
    case needsInput
    /// Finished a turn and waiting for your next prompt.
    case ready
    /// Started, nothing asked yet.
    case idle

    /// Sort order in the panel: what needs you first.
    var priority: Int {
        switch self {
        case .needsInput: return 0
        case .ready: return 1
        case .working: return 2
        case .idle: return 3
        }
    }
}

/// One agent session, as last reported by its hooks. Stored as one JSON file per session.
struct AgentSession: Codable, Identifiable, Sendable, Equatable {
    var agent: AgentKind
    var sessionId: String
    var cwd: String
    var state: AgentState
    var message: String?
    /// The agent process (the hook's first non shell ancestor). Used to drop dead sessions.
    var pid: Int32?
    /// Codex only: the `codex` process in the terminal tab. Codex runs hooks from a shared
    /// background service, so `pid` is that service; DevPorts binds the tab's process later.
    var clientPid: Int32? = nil
    /// Bundle ID of the app hosting the terminal (Ghostty, iTerm, VS Code...), for focusing it.
    var hostApp: String?
    var termProgram: String?
    var itermSession: String?
    var tmuxPane: String?
    var stateSince: Date
    var turnStartedAt: Date?
    var updatedAt: Date

    var id: String { "\(agent.rawValue)-\(sessionId)" }
}

/// `DevPorts --agent-event <claude|codex>`: called by the agent's hooks with the hook JSON on stdin.
/// It records the new state in a file the app watches. It must stay fast, print nothing, and
/// always exit 0 (a non zero exit can block the agent's tool call).
enum AgentEvents {
    static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["DEVPORTS_AGENT_DIR"] {
            return URL(fileURLWithPath: override)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DevPorts/agents")
    }

    static func handle(agent: AgentKind, input: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let sessionId = json["session_id"] as? String, !sessionId.isEmpty else { return }
        let file = fileURL(agent: agent, sessionId: sessionId)
        let event = json["hook_event_name"] as? String ?? ""

        if event == "SessionEnd" {
            try? FileManager.default.removeItem(at: file)
            return
        }

        let previous = (try? Data(contentsOf: file)).flatMap { try? decoder.decode(AgentSession.self, from: $0) }
        guard let (state, message) = transition(event: event, json: json, previous: previous) else { return }

        let now = Date()
        let env = ProcessInfo.processInfo.environment
        var session = previous ?? AgentSession(
            agent: agent, sessionId: sessionId, cwd: "", state: state, message: nil,
            pid: agentPID(), hostApp: env["__CFBundleIdentifier"], termProgram: env["TERM_PROGRAM"],
            itermSession: env["ITERM_SESSION_ID"], tmuxPane: env["TMUX_PANE"],
            stateSince: now, turnStartedAt: nil, updatedAt: now)

        if let cwd = json["cwd"] as? String, !cwd.isEmpty { session.cwd = cwd }
        if session.pid == nil { session.pid = agentPID() }
        if event == "UserPromptSubmit" { session.turnStartedAt = now }
        if state == .ready && session.turnStartedAt == nil { session.turnStartedAt = session.stateSince }

        // PreToolUse and PostToolUse fire constantly; skip the write when nothing visible changed.
        if let previous, previous.state == state, previous.message == message, previous.cwd == session.cwd,
           event != "UserPromptSubmit" {
            return
        }
        if previous?.state != state { session.stateSince = now }
        session.state = state
        session.message = message
        session.updatedAt = now
        write(session, to: file)
    }

    /// New (state, message) for a hook event, or nil to leave the file alone.
    static func transition(event: String, json: [String: Any], previous: AgentSession?) -> (AgentState, String?)? {
        let tool = json["tool_name"] as? String
        switch event {
        case "SessionStart":
            // Resuming or clearing keeps a pending "ready" visible; a fresh session is idle.
            if let previous, previous.state == .ready { return nil }
            return (.idle, nil)
        case "UserPromptSubmit":
            return (.working, nil)
        case "PreToolUse":
            if tool == "AskUserQuestion" { return (.needsInput, "Has a question for you") }
            if tool == "ExitPlanMode" { return (.needsInput, "Plan ready for review") }
            return (.working, nil)
        case "PostToolUse":
            // Also the signal that a permission prompt was approved.
            return (.working, nil)
        case "PermissionRequest":
            return (.needsInput, permissionMessage(tool: tool, input: json["tool_input"] as? [String: Any]))
        case "Notification":
            let type = json["notification_type"] as? String
            let text = json["message"] as? String
            let isPermission = type == "permission_prompt" || (type == nil && text?.localizedCaseInsensitiveContains("permission") == true)
            if isPermission || type == "elicitation_dialog" {
                // PermissionRequest usually arrived first with a more specific message; keep it.
                if let previous, previous.state == .needsInput, previous.message != nil { return (.needsInput, previous.message) }
                return (.needsInput, text)
            }
            // "idle_prompt" and others: nothing new, the state is already ready or idle.
            return nil
        case "Stop":
            var text = json["last_assistant_message"] as? String
            if text == nil, let path = json["transcript_path"] as? String { text = lastAssistantText(transcript: path) }
            return (.ready, text.map(summarize))
        case "Interrupt":
            // Codex: you pressed Esc. It waits for you, like after a finished turn.
            return (.ready, "Interrupted")
        default:
            return nil
        }
    }

    private static func permissionMessage(tool: String?, input: [String: Any]?) -> String {
        guard let tool else { return "Needs your permission" }
        // Claude sends the command as a string; Codex may send an argv array.
        let command = input?["command"] as? String
            ?? (input?["command"] as? [String])?.joined(separator: " ")
        if let command, !command.isEmpty {
            return "Wants to run: " + summarize(command)
        }
        if let path = input?["file_path"] as? String {
            return "Wants to use \(tool) on \((path as NSString).lastPathComponent)"
        }
        return "Wants to use \(tool)"
    }

    /// One line, at most 160 characters.
    static func summarize(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > 160 ? String(line.prefix(159)) + "…" : line
    }

    /// Last assistant text in a Claude Code transcript (JSONL). Reads only the tail of the file.
    static func lastAssistantText(transcript path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 262_144 ? size - 262_144 : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").reversed() {
            guard line.contains("\"assistant\""),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["type"] as? String == "assistant",
                  let message = obj["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { continue }
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    // MARK: Storage

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    static func fileURL(agent: AgentKind, sessionId: String) -> URL {
        let safe = sessionId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return directory.appendingPathComponent("\(agent.rawValue)-\(safe).json")
    }

    static func write(_ session: AgentSession, to file: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(session) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// Writes `new` only if the file still holds `old`, so a hook that just wrote is never overwritten.
    /// (A hook could still land between the check and the write; the window is a few microseconds.)
    static func replace(_ old: AgentSession, with new: AgentSession) -> Bool {
        let file = fileURL(agent: old.agent, sessionId: old.sessionId)
        guard let data = try? Data(contentsOf: file),
              let current = try? decoder.decode(AgentSession.self, from: data),
              current.updatedAt == old.updatedAt else { return false }
        write(new, to: file)
        return true
    }

    static func remove(_ session: AgentSession) {
        try? FileManager.default.removeItem(at: fileURL(agent: session.agent, sessionId: session.sessionId))
    }

    /// Every recorded session. Sessions whose agent process is gone are deleted.
    static func loadAll() -> [AgentSession] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var result: [AgentSession] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let session = try? decoder.decode(AgentSession.self, from: data) else { continue }
            if isAlive(session) {
                result.append(session)
            } else {
                try? fm.removeItem(at: file)
            }
        }
        return result
    }

    private static func isAlive(_ session: AgentSession) -> Bool {
        // Codex: the hook's process is a shared service that outlives the tabs. Its tab process,
        // once bound, decides; until then AgentStore checks the open Codex tabs.
        if session.agent == .codex {
            guard let client = session.clientPid else { return true }
            return kill(client, 0) == 0 || errno == EPERM
        }
        guard let pid = session.pid else {
            // No process to check: give up on it after a day without news.
            return Date().timeIntervalSince(session.updatedAt) < 86_400
        }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    // MARK: Process tree

    /// The agent process: walk up from the hook, past the shells that ran it.
    private static func agentPID() -> Int32? {
        let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env"]
        var pid = getppid()
        for _ in 0..<6 {
            guard pid > 1, let (parent, name) = processInfo(pid) else { return nil }
            if !shells.contains(name) { return pid }
            pid = parent
        }
        return nil
    }

    private static func processInfo(_ pid: Int32) -> (parent: Int32, name: String)? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return (info.kp_eproc.e_ppid, name)
    }

    // MARK: Setup

    /// Hook settings to paste into `~/.claude/settings.json` (or a Codex `hooks.json`).
    static func hooksJSON(agent: AgentKind) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: ["hooks": hooks(agent: agent)],
                                                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The `hooks` object: event name -> [{matcher?, hooks: [command]}].
    static func hooks(agent: AgentKind) -> [String: Any] {
        let installed = NSHomeDirectory() + "/Applications/DevPorts.app/Contents/MacOS/DevPorts"
        let binary = FileManager.default.isExecutableFile(atPath: installed)
            ? installed
            : (Bundle.main.executablePath ?? CommandLine.arguments[0])
        let command = "'\(binary)' \(AgentHooks.marker) \(agent.rawValue)"
        let hook: [String: Any] = ["type": "command", "command": command, "timeout": 5]
        let events = agent == .claude
            ? ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest",
               "Notification", "Stop", "SessionEnd"]
            : ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest",
               "Stop", "Interrupt", "SessionEnd"]
        let toolEvents: Set<String> = ["PreToolUse", "PostToolUse", "PermissionRequest"]
        // Codex matchers are regular expressions, where a bare "*" is invalid.
        let matchAll = agent == .claude ? "*" : ".*"
        var hooks: [String: Any] = [:]
        for event in events {
            var entry: [String: Any] = ["hooks": [hook]]
            if toolEvents.contains(event) { entry["matcher"] = matchAll }
            hooks[event] = [entry]
        }
        return hooks
    }
}
