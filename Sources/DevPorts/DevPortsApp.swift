import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        // Called by agent hooks: record the event and exit 0, whatever happens.
        if let i = args.firstIndex(of: "--agent-event") {
            if i + 1 < args.count, let agent = AgentKind(rawValue: args[i + 1]) {
                AgentEvents.handle(agent: agent, input: FileHandle.standardInput.readDataToEndOfFile())
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--print-hooks") {
            let agent = i + 1 < args.count ? AgentKind(rawValue: args[i + 1]) ?? .claude : .claude
            print(AgentEvents.hooksJSON(agent: agent))
            return
        }
        if args.contains("--agents-debug") {
            let table = AgentProcesses.all()
            print("Codex tabs:")
            for c in AgentProcesses.codexClients(in: table) {
                print("  pid \(c.pid)  \(c.cwd)  \(c.env["__CFBundleIdentifier"] ?? "?")  argv=\(c.argv.joined(separator: " "))")
            }
            print("Sessions:")
            for s in AgentEvents.loadAll() {
                let tab = s.agent == .codex ? CodexLogs.tab(for: s.sessionId).map { "log match: tab \($0)" } ?? "log match: none" : ""
                print("  \(s.id.prefix(16))  \(s.state)  pid \(s.pid ?? 0)  client \(s.clientPid ?? 0)  \(tab)")
            }
            return
        }
        if args.contains("--notification-settings") {
            AgentNotifier.printSettings()
            return
        }
        if args.contains("--install-hooks") {
            print(AgentHooks.installAll())
            return
        }
        if args.contains("--uninstall-hooks") {
            print(AgentHooks.uninstallAll())
            return
        }
        if args.contains("--list") {
            CLI.list(showAll: args.contains("--all"))
            return
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            MainActor.assumeIsolated {
                Snapshot.run(path: args[i + 1], dark: args.contains("--dark"), hover: args.contains("--hover"))
            }
            return
        }
        if let i = args.firstIndex(of: "--kill"), i + 1 < args.count, let port = Int(args[i + 1]) {
            exit(CLI.kill(port: port) ? 0 : 1)
        }
        DevPortsApp.main()
    }
}

struct DevPortsApp: App {
    @State private var store = PortStore()

    var body: some Scene {
        MenuBarExtra {
            MenuView(store: store)
        } label: {
            Image(nsImage: MenuBarIcon.image(count: store.killable.count, waiting: store.agents.needingInput))
        }
        .menuBarExtraStyle(.window)
    }
}

/// `DevPorts --list [--all]` prints what the menu would show. Handy for tuning the filter.
enum CLI {
    static func list(showAll: Bool) {
        let ports = PortScanner.scan().filter { showAll || $0.kind != .system }
        if ports.isEmpty {
            print("No dev servers listening.")
            return
        }
        func pad(_ s: String, _ n: Int) -> String {
            s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
        }
        print(pad("PORT", 7) + pad("PID", 8) + pad("KIND", 8) + pad("GROUP", 14) + pad("TYPE", 16) + pad("PROJECT", 26)
              + pad("BRANCH", 14) + pad("UP", 9) + pad("MEM", 8) + "LAN")
        for p in ports {
            let up = p.startedAt.map { Format.duration(Date().timeIntervalSince($0)) } ?? ""
            let mem = p.memoryBytes.map(Format.memory) ?? ""
            let fwd = p.forwardsTo.map { " -> :\($0)" } ?? ""
            print(pad(String(p.port), 7) + pad(String(p.pid), 8) + pad("\(p.kind)", 8) + pad(p.groupName ?? "", 14)
                  + pad(p.badge, 16) + pad(p.titleInGroup + fwd, 26) + pad(p.branch ?? "", 14) + pad(up, 9) + pad(mem, 8) + (p.exposed ? "yes" : ""))
        }
    }

    /// `DevPorts --kill <port>` stops what holds the port, if it is a dev or docker entry.
    static func kill(port: Int) -> Bool {
        let matches = PortScanner.scan().filter { $0.port == port }
        guard let target = matches.first else {
            print("Nothing listening on :\(port)")
            return false
        }
        guard target.kind != .system else {
            print(":\(port) belongs to \(target.processName) (system), not killing it from the CLI")
            return false
        }
        if let error = ProcessKiller.stop(target) {
            print("Failed: \(error)")
            return false
        }
        print("Stopped \(target.title) (\(target.pid)) on :\(port)")
        return true
    }
}
