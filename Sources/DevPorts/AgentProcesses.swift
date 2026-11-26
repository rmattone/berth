import Darwin
import SQLite3
import Foundation

/// Process table helpers for agent sessions (no shelling out to ps or lsof).
enum AgentProcesses {
    struct Process {
        let pid: Int32
        let parent: Int32
        let name: String
        let start: Date
    }

    /// A Codex terminal client: the `codex` process running in a terminal tab.
    ///
    /// Codex runs its hooks and the commands it is approved to run from a shared background
    /// service (`codex app-server`), which outlives the tabs. So the hook's own process tree says
    /// nothing about which tab a session lives in; the client process does.
    struct CodexClient {
        let pid: Int32
        let cwd: String
        let argv: [String]
        let start: Date
        let env: [String: String]
    }

    static func all() -> [Process] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        size += size / 8  // the table can grow between the two calls
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride)
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [] }
        return procs.prefix(size / MemoryLayout<kinfo_proc>.stride).map { p in
            let name = withUnsafeBytes(of: p.kp_proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let tv = p.kp_proc.p_un.__p_starttime
            return Process(pid: p.kp_proc.p_pid, parent: p.kp_eproc.e_ppid, name: name,
                           start: Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000))
        }
    }

    static func cwd(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// argv and environment of a process owned by the same user (KERN_PROCARGS2).
    static func arguments(of pid: Int32) -> (argv: [String], env: [String: String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        // Layout: argc, exec path, NUL padding, argv strings, env strings, then an empty string.
        var strings: [String] = []
        var i = 4
        while i < size && buffer[i] != 0 { i += 1 }  // exec path
        while i < size && buffer[i] == 0 { i += 1 }  // padding
        var start = i
        while i < size {
            if buffer[i] == 0 {
                if i == start { break }
                strings.append(String(decoding: buffer[start..<i], as: UTF8.self))
                start = i + 1
            }
            i += 1
        }
        let argv = Array(strings.prefix(argc))
        var env: [String: String] = [:]
        for entry in strings.dropFirst(argc) {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            env[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
        }
        return (argv, env)
    }

    /// Codex clients running in terminals: `codex` processes that are not the background service.
    static func codexClients(in table: [Process]) -> [CodexClient] {
        table.filter { $0.name == "codex" }.compactMap { p in
            guard let (argv, env) = arguments(of: p.pid),
                  !argv.contains(where: { $0 == "app-server" || $0 == "mcp" || $0 == "mcp-server" }),
                  let cwd = cwd(of: p.pid) else { return nil }
            return CodexClient(pid: p.pid, cwd: cwd, argv: argv, start: p.start, env: env)
        }
    }

    /// Newest process started under each `parents` pid, per working folder. Stands for
    /// "a command just started in this folder" (DevPorts' own hook runs excluded).
    static func newestCommands(under parents: Set<Int32>, in table: [Process]) -> [String: Date] {
        guard !parents.isEmpty else { return [:] }
        var result: [String: Date] = [:]
        for p in table where parents.contains(p.parent) && p.name != "DevPorts" {
            guard let dir = cwd(of: p.pid) else { continue }
            if p.start > result[dir] ?? .distantPast { result[dir] = p.start }
        }
        return result
    }
}

/// Reads Codex's own log database (`~/.codex/logs_2.sqlite`, undocumented) to tell which terminal
/// tab shows a session. The background service logs each session's activity with its ID, and each
/// tab logs the answer chunks it renders (`codex_tui::markdown_stream`) under its pid. The tab whose
/// rendering happens in the same seconds as the session's activity is the one showing it.
enum CodexLogs {
    static var path: String { NSHomeDirectory() + "/.codex/logs_2.sqlite" }

    /// Pid of the tab showing `sessionId`, when the logs point at one tab clearly.
    static func tab(for sessionId: String) -> Int32? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        let sql = """
            SELECT process_uuid, COUNT(DISTINCT ts) FROM logs
            WHERE target = 'codex_tui::markdown_stream'
              AND ts IN (SELECT DISTINCT ts FROM logs WHERE thread_id = ?1 ORDER BY ts DESC LIMIT 300)
            GROUP BY process_uuid ORDER BY 2 DESC LIMIT 2
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, sessionId, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))

        var rows: [(pid: Int32, seconds: Int)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 0) else { continue }
            // "pid:4927:<uuid>"
            let parts = String(cString: text).split(separator: ":")
            guard parts.count >= 2, parts[0] == "pid", let pid = Int32(parts[1]) else { continue }
            rows.append((pid, Int(sqlite3_column_int(statement, 1))))
        }
        guard let best = rows.first, best.seconds >= 2 else { return nil }
        if rows.count > 1 && best.seconds < rows[1].seconds * 2 { return nil }  // not clear enough
        return best.pid
    }
}
