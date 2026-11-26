import Foundation
import Observation

@Observable
@MainActor
final class PortStore {
    private(set) var ports: [ListeningPort] = []
    private(set) var busy: Set<String> = []
    private(set) var errors: [String: String] = [:]
    private(set) var lanIP: String?
    var showAll = false
    let agents = AgentStore()

    private var refreshing = false
    static let interval: Duration = .seconds(5)

    var killable: [ListeningPort] { ports.filter { $0.kind != .system } }
    var visible: [ListeningPort] { showAll ? ports : killable }

    init() {
        Task { [weak self] in
            while let self {
                await self.refresh()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        let scanned = await Task.detached { PortScanner.scan() }.value
        ports = scanned
        lanIP = LAN.ipv4()
        let ids = Set(scanned.map(\.id))
        errors = errors.filter { ids.contains($0.key) }
    }

    func stop(_ port: ListeningPort, force: Bool = false, refreshAfter: Bool = true) async {
        busy.insert(port.id)
        errors[port.id] = nil
        let error = await Task.detached { ProcessKiller.stop(port, force: force) }.value
        busy.remove(port.id)
        if let error { errors[port.id] = error }
        if refreshAfter { await refresh() }
    }

    /// Stops every dev and docker entry, never `.system` ones.
    func stopAll() async {
        await stop(all: killable)
    }

    func stop(all ports: [ListeningPort]) async {
        // One process (or container) can hold several ports; stop it once.
        var seen = Set<String>()
        let targets = ports.filter { $0.kind != .system }.filter { seen.insert($0.container?.id ?? "pid\($0.pid)").inserted }
        await withTaskGroup(of: Void.self) { group in
            for port in targets {
                group.addTask { await self.stop(port, refreshAfter: false) }
            }
        }
        await refresh()
    }
}
