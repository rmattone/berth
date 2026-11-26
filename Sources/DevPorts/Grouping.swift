import Foundation

/// Puts related rows into the same project:
///
/// 1. Same git project (worktrees folded into their repository).
/// 2. A server whose command line names another listening port (a proxy, usually).
/// 3. A server holding a TCP connection to another listening port (proxy to app).
///    Connections come and go, so once seen a link is remembered while both rows live.
/// 4. Containers join at most one project: their compose folder, else a name segment
///    matching a project ("acme-demo-db" -> "acme"), else the apps
///    connected to them when those all belong to one project.
enum Grouping {
    private struct Seed {
        let key: String
        let name: String
    }

    static func apply(to rows: inout [ListeningPort]) {
        let candidates = rows.indices.filter { rows[$0].kind != .system }
        guard !candidates.isEmpty else { return }

        var uf = UnionFind(count: rows.count)
        let seeds = rows.map(seed)
        let devs = candidates.filter { rows[$0].kind == .dev }
        let containers = candidates.filter { rows[$0].kind == .docker }

        // Dev servers that use each container (by command line or connection).
        var users: [Int: Set<Int>] = [:]

        // 1. Same git project.
        var devByKey: [String: Int] = [:]
        for i in devs {
            guard let key = seeds[i]?.key else { continue }
            if let j = devByKey[key] { uf.union(i, j) } else { devByKey[key] = i }
        }

        // 2. Command line names another server's port.
        for i in devs {
            for j in candidates where rows[j].pid != rows[i].pid && mentions(rows[i].command, port: rows[j].port) {
                if rows[j].kind == .docker {
                    users[j, default: []].insert(i)
                } else {
                    uf.union(i, j)
                    if rows[i].forwardsTo == nil { rows[i].forwardsTo = rows[j].port }
                }
            }
        }

        // 3. Live connections, plus the ones remembered from earlier scans.
        let byPort = Dictionary(candidates.map { (rows[$0].port, $0) }, uniquingKeysWith: { a, _ in a })
        var observed: [(String, String)] = []
        for (pid, remotePort) in loopbackConnections(from: Array(Set(devs.map { rows[$0].pid }))) {
            guard let j = byPort[remotePort], rows[j].pid != pid else { continue }
            for i in devs where rows[i].pid == pid { observed.append((rows[i].id, rows[j].id)) }
        }
        let indexByID = Dictionary(candidates.map { (rows[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        for (a, b) in LinkMemory.shared.update(adding: observed, alive: Set(indexByID.keys)) {
            guard let x = indexByID[a], let y = indexByID[b] else { continue }
            switch (rows[x].kind, rows[y].kind) {
            case (.dev, .dev): uf.union(x, y)
            case (.dev, .docker): users[y, default: []].insert(x)
            case (.docker, .dev): users[x, default: []].insert(y)
            default: break
            }
        }

        // 4. Containers join at most one project, so a shared database never merges two.
        //    Compose folder, then container name, then the apps using it (if they agree).
        let devByName = Dictionary(
            devs.compactMap { i in seeds[i].map { ($0.name.lowercased(), i) } },
            uniquingKeysWith: { a, _ in a })
        var containerByKey: [String: Int] = [:]
        for j in containers {
            if let key = seeds[j]?.key, let i = devByKey[key] {
                uf.union(i, j)
                continue
            }
            let tokens = Set((rows[j].container?.name ?? "").lowercased()
                .split(whereSeparator: { "-_.".contains($0) }).map(String.init))
            let named = Set(tokens.compactMap { devByName[$0] }.map { uf.find($0) })
            if named.count == 1, let target = named.first {
                uf.union(target, j)
                continue
            }
            let used = Set((users[j] ?? []).map { uf.find($0) })
            if used.count == 1, let target = used.first {
                uf.union(target, j)
                continue
            }
            // Same compose project, no dev server: group the containers together.
            if let key = seeds[j]?.key {
                if let other = containerByKey[key] { uf.union(other, j) } else { containerByKey[key] = j }
            }
        }

        // Name each set after its main server: a dev row that is not a proxy wins.
        let sets = Dictionary(grouping: candidates, by: { uf.find($0) })
        for (_, members) in sets {
            let named = members.first { rows[$0].kind == .dev && rows[$0].forwardsTo == nil && seeds[$0] != nil }
                ?? members.first { rows[$0].kind == .dev && seeds[$0] != nil }
                ?? members.first { seeds[$0] != nil }
            let key = named.flatMap { seeds[$0]?.key } ?? "row:\(rows[members[0]].id)"
            let name = named.flatMap { seeds[$0]?.name } ?? rows[members[0]].title
            for i in members {
                rows[i].groupKey = key
                rows[i].groupName = name
            }
        }
    }

    private static func seed(_ row: ListeningPort) -> Seed? {
        switch row.kind {
        case .system:
            return nil
        case .dev:
            let path = row.projectRoot ?? row.cwd
            if let g = ProjectInfo.gitGroup(for: path) { return Seed(key: g.key, name: g.name) }
            guard row.folder != nil else { return nil }
            return Seed(key: path, name: row.title)
        case .docker:
            guard let c = row.container else { return nil }
            if let dir = c.composeDir {
                if let g = ProjectInfo.gitGroup(for: dir) { return Seed(key: g.key, name: g.name) }
                return Seed(key: dir, name: c.composeProject ?? (dir as NSString).lastPathComponent)
            }
            if let project = c.composeProject { return Seed(key: "compose:\(project)", name: project) }
            return nil
        }
    }

    /// True when `command` contains `port` as a standalone number.
    static func mentions(_ command: String, port: Int) -> Bool {
        let needle = String(port)
        var search = command.startIndex..<command.endIndex
        while let r = command.range(of: needle, range: search) {
            let before = r.lowerBound > command.startIndex ? command[command.index(before: r.lowerBound)] : " "
            let after = r.upperBound < command.endIndex ? command[r.upperBound] : " "
            if !before.isNumber && !after.isNumber { return true }
            search = r.upperBound..<command.endIndex
        }
        return false
    }

    /// (pid, remote port) for each established TCP connection to a loopback address.
    private static func loopbackConnections(from pids: [Int32]) -> [(Int32, Int)] {
        guard !pids.isEmpty else { return [] }
        let list = pids.map(String.init).joined(separator: ",")
        let out = Shell.run("/usr/sbin/lsof", ["-nP", "-a", "-iTCP", "-sTCP:ESTABLISHED", "-p", list, "-F", "pn"]).output
        var pid: Int32 = 0
        var result: [(Int32, Int)] = []
        for line in out.split(separator: "\n") {
            guard let tag = line.first else { continue }
            if tag == "p" { pid = Int32(line.dropFirst()) ?? 0; continue }
            guard tag == "n", let arrow = line.range(of: "->") else { continue }
            let remote = line[arrow.upperBound...]
            guard let colon = remote.lastIndex(of: ":"), let port = Int(remote[remote.index(after: colon)...]) else { continue }
            let host = remote[..<colon]
            if host.hasPrefix("127.") || host == "[::1]" { result.append((pid, port)) }
        }
        return result
    }
}

/// Links seen in earlier scans, kept while both rows are still listening.
final class LinkMemory: @unchecked Sendable {
    static let shared = LinkMemory()
    private var links: Set<[String]> = []
    private let lock = NSLock()

    func update(adding new: [(String, String)], alive: Set<String>) -> [(String, String)] {
        lock.lock()
        defer { lock.unlock() }
        for (a, b) in new { links.insert([a, b].sorted()) }
        links = links.filter { alive.contains($0[0]) && alive.contains($0[1]) }
        return links.map { ($0[0], $0[1]) }
    }
}

private struct UnionFind {
    private var parent: [Int]
    private var sizes: [Int]

    init(count: Int) {
        parent = Array(0..<count)
        sizes = Array(repeating: 1, count: count)
    }

    mutating func find(_ x: Int) -> Int {
        var r = x
        while parent[r] != r { r = parent[r] }
        var c = x
        while parent[c] != r { let next = parent[c]; parent[c] = r; c = next }
        return r
    }

    mutating func union(_ a: Int, _ b: Int) {
        let ra = find(a), rb = find(b)
        guard ra != rb else { return }
        let (big, small) = sizes[ra] >= sizes[rb] ? (ra, rb) : (rb, ra)
        parent[small] = big
        sizes[big] += sizes[small]
    }

    mutating func size(of x: Int) -> Int { sizes[find(x)] }
}
