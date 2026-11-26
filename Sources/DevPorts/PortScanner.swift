import Foundation

enum PortKind: Sendable {
    case dev, docker, system
}

struct ContainerInfo: Hashable, Sendable {
    let id: String
    let name: String
    let image: String
    let status: String
    let internalPort: Int?
    let composeProject: String?
    let composeDir: String?
}

struct ListeningPort: Identifiable, Hashable, Sendable {
    let port: Int
    let pid: Int32
    let processName: String
    let command: String
    let cwd: String
    let kind: PortKind
    /// Reachable from other machines (bound to *, 0.0.0.0, [::] or a LAN address).
    let exposed: Bool
    let memoryBytes: Int64?
    let cpuPercent: Double?
    let startedAt: Date?
    let projectRoot: String?
    let branch: String?
    let framework: Framework
    let container: ContainerInfo?

    /// Filled in by `Grouping`: rows sharing a key belong to the same project.
    var groupKey: String? = nil
    var groupName: String? = nil
    /// Port of another local server this one forwards to (named in its command line).
    var forwardsTo: Int? = nil

    var id: String { "\(pid)-\(port)" }

    /// Title inside a project card: drop what the card header already says.
    var titleInGroup: String {
        if forwardsTo != nil { return "Proxy" }
        if let c = container, let g = groupName?.lowercased() {
            let name = c.name
            for sep in ["-", "_", "."] where name.lowercased().hasPrefix(g + sep) && name.count > g.count + 1 {
                return String(name.dropFirst(g.count + 1))
            }
        }
        return title
    }

    var title: String {
        if let container { return container.name }
        if let projectRoot { return (projectRoot as NSString).lastPathComponent }
        if kind == .system { return processName }
        let last = (cwd as NSString).lastPathComponent
        return last.isEmpty || last == "/" ? processName : last
    }

    var badge: String {
        if let container { return (container.image as NSString).lastPathComponent }
        return framework == .unknown ? processName : framework.rawValue
    }

    /// Folder to open in the editor, terminal or Finder.
    var folder: String? {
        if let projectRoot { return projectRoot }
        let home = NSHomeDirectory()
        return cwd.hasPrefix(home + "/") ? cwd : nil
    }

    var localURL: URL? { URL(string: "http://localhost:\(port)") }

    var tooltip: String {
        if let c = container {
            return "\(c.image)  (\(c.id))\n\(c.status)"
        }
        return "\(command)\n\(cwd)\npid \(pid)"
    }
}

enum PortScanner {
    private struct RawListener {
        let pid: Int32
        let name: String
        let port: Int
        var exposed: Bool
    }

    private struct ProcStats {
        let rssKB: Int64
        let cpu: Double
        let elapsed: TimeInterval
        let command: String
    }

    static func scan() -> [ListeningPort] {
        let listeners = listeningSockets()
        let pids = Array(Set(listeners.map(\.pid)))
        let cwds = workingDirectories(pids)
        let stats = processStats(pids)
        let now = Date()

        let needsDocker = listeners.contains {
            PortFilter.classify(name: $0.name, port: $0.port, cwd: "") == .docker
        }
        let containers = needsDocker ? DockerLookup.containersByHostPort() : [:]

        var result: [ListeningPort] = []
        for l in listeners {
            let cwd = cwds[l.pid] ?? ""
            let st = stats[l.pid]
            let command = st?.command ?? l.name
            var kind = PortFilter.classify(name: l.name, port: l.port, cwd: cwd)
            var container: ContainerInfo?
            if kind == .docker {
                container = containers[l.port]
                // Port held by the Docker backend itself, not by a container.
                if container == nil { kind = .system }
            }

            let root = kind == .dev ? ProjectInfo.root(for: cwd) : nil
            let framework: Framework
            if let container {
                framework = Framework.detect(image: container.image)
            } else {
                framework = Framework.detect(name: l.name, command: command)
            }

            result.append(ListeningPort(
                port: l.port, pid: l.pid, processName: l.name, command: command, cwd: cwd,
                kind: kind, exposed: l.exposed,
                memoryBytes: kind == .docker ? nil : st.map { $0.rssKB * 1024 },
                cpuPercent: kind == .docker ? nil : st?.cpu,
                startedAt: kind == .docker ? nil : st.map { now.addingTimeInterval(-$0.elapsed) },
                projectRoot: root,
                branch: kind == .dev ? ProjectInfo.gitBranch(for: root ?? cwd) : nil,
                framework: framework,
                container: container
            ))
        }
        Grouping.apply(to: &result)
        return result.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
    }

    /// `lsof -F` output: one field per line, prefixed by its type letter.
    private static func listeningSockets() -> [RawListener] {
        let out = Shell.run("/usr/sbin/lsof", ["-nP", "+c", "0", "-iTCP", "-sTCP:LISTEN", "-F", "pcn"]).output
        var pid: Int32 = 0
        var name = ""
        var index: [String: Int] = [:]
        var result: [RawListener] = []
        for line in out.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = line.dropFirst()
            switch tag {
            case "p": pid = Int32(value) ?? 0
            case "c": name = String(value)
            case "n":
                // "*:5173", "127.0.0.1:8000", "[::1]:3000"
                guard let colon = value.lastIndex(of: ":"),
                      let port = Int(value[value.index(after: colon)...]) else { continue }
                let exposed = !isLoopback(String(value[..<colon]))
                // IPv4 and IPv6 sockets of the same process show up twice.
                let key = "\(pid)-\(port)"
                if let i = index[key] {
                    result[i].exposed = result[i].exposed || exposed
                } else {
                    index[key] = result.count
                    result.append(RawListener(pid: pid, name: name, port: port, exposed: exposed))
                }
            default: break
            }
        }
        return result
    }

    private static func isLoopback(_ address: String) -> Bool {
        address.hasPrefix("127.") || address == "[::1]" || address == "localhost"
    }

    private static func workingDirectories(_ pids: [Int32]) -> [Int32: String] {
        guard !pids.isEmpty else { return [:] }
        let list = pids.map(String.init).joined(separator: ",")
        // lsof exits non zero if a pid vanished meanwhile; the output is still usable.
        let out = Shell.run("/usr/sbin/lsof", ["-a", "-d", "cwd", "-p", list, "-F", "n"]).output
        var pid: Int32 = 0
        var result: [Int32: String] = [:]
        for line in out.split(separator: "\n") {
            guard let tag = line.first else { continue }
            if tag == "p" { pid = Int32(line.dropFirst()) ?? 0 }
            if tag == "n" { result[pid] = String(line.dropFirst()) }
        }
        return result
    }

    private static func processStats(_ pids: [Int32]) -> [Int32: ProcStats] {
        guard !pids.isEmpty else { return [:] }
        let list = pids.map(String.init).joined(separator: ",")
        let out = Shell.run("/bin/ps", ["-ww", "-o", "pid=,rss=,%cpu=,etime=,command=", "-p", list]).output
        var result: [Int32: ProcStats] = [:]
        for line in out.split(separator: "\n") {
            // First four fields are whitespace separated, the rest is the command.
            var rest = Substring(line)
            var fields: [Substring] = []
            for _ in 0..<4 {
                rest = rest.drop { $0 == " " }
                guard let end = rest.firstIndex(of: " ") else { break }
                fields.append(rest[..<end])
                rest = rest[end...]
            }
            guard fields.count == 4, let pid = Int32(fields[0]) else { continue }
            result[pid] = ProcStats(
                rssKB: Int64(fields[1]) ?? 0,
                cpu: Double(fields[2]) ?? 0,
                elapsed: parseElapsed(String(fields[3])),
                command: String(rest.drop { $0 == " " })
            )
        }
        return result
    }

    /// ps etime: "[[dd-]hh:]mm:ss"
    private static func parseElapsed(_ s: String) -> TimeInterval {
        var days = 0.0
        var clock = Substring(s)
        if let dash = s.firstIndex(of: "-") {
            days = Double(s[..<dash]) ?? 0
            clock = s[s.index(after: dash)...]
        }
        let parts = clock.split(separator: ":").compactMap { Double($0) }
        let seconds = parts.reduce(0) { $0 * 60 + $1 }
        return days * 86400 + seconds
    }
}

enum DockerLookup {
    private static let portPattern = try! NSRegularExpression(pattern: #":(\d+)(?:-(\d+))?->(\d+)"#)

    /// One `docker ps` call, indexed by published host port.
    static func containersByHostPort() -> [Int: ContainerInfo] {
        let format = [
            "{{.ID}}", "{{.Names}}", "{{.Image}}", "{{.Status}}", "{{.Ports}}",
            "{{.Label \"com.docker.compose.project\"}}",
            "{{.Label \"com.docker.compose.project.working_dir\"}}",
        ].joined(separator: "\t")
        let r = Shell.run("docker", ["ps", "--format", format])
        guard r.status == 0 else { return [:] }
        var result: [Int: ContainerInfo] = [:]
        for line in r.output.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 7 else { continue }
            let ports = f[4]
            let range = NSRange(ports.startIndex..., in: ports)
            for m in portPattern.matches(in: ports, range: range) {
                func group(_ i: Int) -> Int? {
                    Range(m.range(at: i), in: ports).flatMap { Int(ports[$0]) }
                }
                guard let start = group(1), let inner = group(3) else { continue }
                let end = group(2) ?? start
                for (offset, host) in (start...end).enumerated() {
                    result[host] = ContainerInfo(id: f[0], name: f[1], image: f[2], status: f[3],
                                                 internalPort: inner + offset,
                                                 composeProject: f[5].isEmpty ? nil : f[5],
                                                 composeDir: f[6].isEmpty ? nil : f[6])
                }
            }
        }
        return result
    }
}
