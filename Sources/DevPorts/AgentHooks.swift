import Foundation

/// Adds and removes the DevPorts hooks in each agent's config file.
///
/// Only entries whose command contains `marker` are touched, so your own hooks stay as they are.
/// Installing twice is harmless: old DevPorts entries are replaced (for example after the app moved).
/// Each file is backed up as `<file>.bak-devports` before the first change.
enum AgentHooks {
    static let marker = "--agent-event"

    enum Status: Equatable {
        /// The agent's config folder is missing: the agent is not installed.
        case unavailable
        case notInstalled
        case installed
    }

    static func configFile(_ agent: AgentKind) -> URL {
        // DEVPORTS_CONFIG_HOME: for testing against copies of the config files.
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DEVPORTS_CONFIG_HOME"] ?? NSHomeDirectory())
        switch agent {
        case .claude: return home.appendingPathComponent(".claude/settings.json")
        case .codex: return home.appendingPathComponent(".codex/hooks.json")
        }
    }

    static func status(_ agent: AgentKind) -> Status {
        let file = configFile(agent)
        guard FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) else { return .unavailable }
        guard let root = try? read(file), let hooks = root["hooks"] as? [String: Any] else { return .notInstalled }
        let ours = hooks.values.contains { entries in
            (entries as? [[String: Any]] ?? []).contains(where: isOurs)
        }
        return ours ? .installed : .notInstalled
    }

    /// Installs for every agent present on this Mac. Returns a one line summary.
    static func installAll() -> String {
        summarize(AgentKind.allCases.map { agent in
            guard status(agent) != .unavailable else { return nil }
            return (agent, Result { try install(agent) })
        }, done: "set up")
    }

    static func uninstallAll() -> String {
        summarize(AgentKind.allCases.map { agent in
            guard status(agent) == .installed else { return nil }
            return (agent, Result { try uninstall(agent) })
        }, done: "removed")
    }

    static func install(_ agent: AgentKind) throws {
        try update(agent) { hooks in
            for (event, new) in AgentEvents.hooks(agent: agent) {
                var entries = hooks[event] as? [[String: Any]] ?? []
                entries.append(contentsOf: new as? [[String: Any]] ?? [])
                hooks[event] = entries
            }
        }
    }

    static func uninstall(_ agent: AgentKind) throws {
        try update(agent) { _ in }
    }

    // MARK: Private

    /// Removes our entries, lets `change` add new ones, drops empty events and writes the file back.
    private static func update(_ agent: AgentKind, _ change: (inout [String: Any]) -> Void) throws {
        let file = configFile(agent)
        var root = try read(file) ?? [:]
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for (event, value) in hooks {
            guard let entries = value as? [[String: Any]] else { continue }
            hooks[event] = entries.filter { !isOurs($0) }
        }
        change(&hooks)
        hooks = hooks.filter { !(($0.value as? [Any])?.isEmpty ?? false) }
        if hooks.isEmpty { root["hooks"] = nil } else { root["hooks"] = hooks }
        try write(root, to: file)
    }

    /// An entry is ours when every command in it is a DevPorts `--agent-event` call.
    private static func isOurs(_ entry: [String: Any]) -> Bool {
        let commands = (entry["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        return !commands.isEmpty && commands.allSatisfy { $0.contains("DevPorts") && $0.contains(marker) }
    }

    /// nil when the file does not exist. Throws when it exists but is not a JSON object,
    /// so a file we cannot parse is never overwritten.
    private static func read(_ file: URL) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HookError.notAnObject(file.lastPathComponent)
        }
        return root
    }

    private static func write(_ root: [String: Any], to file: URL) throws {
        let fm = FileManager.default
        let backup = file.appendingPathExtension("bak-devports")
        if fm.fileExists(atPath: file.path) && !fm.fileExists(atPath: backup.path) {
            try fm.copyItem(at: file, to: backup)
        }
        var data = try JSONSerialization.data(withJSONObject: root,
                                              options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        try data.write(to: file, options: .atomic)
    }

    private static func summarize(_ results: [(AgentKind, Result<Void, Error>)?], done: String) -> String {
        let results = results.compactMap { $0 }
        guard !results.isEmpty else { return "No agent hooks to change." }
        var ok: [String] = []
        var failed: [String] = []
        for (agent, result) in results {
            switch result {
            case .success: ok.append(agent.displayName)
            case let .failure(error): failed.append("\(agent.displayName): \(error.localizedDescription)")
            }
        }
        var parts: [String] = []
        if !ok.isEmpty { parts.append("Hooks \(done) for \(ok.joined(separator: " and ")).") }
        if done == "set up" && ok.contains(AgentKind.codex.displayName) {
            parts.append("Codex asks you to trust them on its next start.")
        }
        parts.append(contentsOf: failed)
        return parts.joined(separator: " ")
    }

    enum HookError: LocalizedError {
        case notAnObject(String)
        var errorDescription: String? {
            switch self {
            case let .notAnObject(name): return "\(name) is not a JSON object, left unchanged"
            }
        }
    }
}
