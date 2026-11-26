import AppKit
import ServiceManagement
import SwiftUI

struct MenuView: View {
    @Bindable var store: PortStore
    /// Snapshot only: render the first row in its hover state.
    var previewHoverFirstRow = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var hooksMessage: String?
    @State private var spinning = false
    @AppStorage(AgentStore.notificationsKey) private var agentNotifications = true

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            content
            Divider().opacity(0.5)
            footer
        }
        .frame(width: 420)
        .task { await store.refresh() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Dev Servers")
                    .font(.system(size: 15, weight: .bold))
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            Spacer()
            Button {
                Task {
                    spinning = true
                    await store.refresh()
                    try? await Task.sleep(for: .milliseconds(250))
                    spinning = false
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .rotationEffect(.degrees(spinning ? 360 : 0))
                    .animation(spinning ? .linear(duration: 0.6).repeatForever(autoreverses: false) : .default,
                               value: spinning)
            }
            .buttonStyle(IconButtonStyle())
            .help("Refresh")
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var summary: String {
        let servers = store.killable
        guard !servers.isEmpty else { return "Nothing running" }
        let memory = servers.compactMap(\.memoryBytes).reduce(0, +)
        var parts = ["\(servers.count) running"]
        if memory > 0 { parts.append(Format.memory(memory)) }
        if servers.contains(where: \.exposed) { parts.append("\(servers.filter(\.exposed).count) on LAN") }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: List

    @ViewBuilder
    private var content: some View {
        let blocks = makeBlocks()
        let sessions = store.agents.sessions
        if blocks.isEmpty && sessions.isEmpty {
            emptyState
        } else {
            let rowCount = blocks.reduce(0) { $0 + $1.ports.count + 1 } + (sessions.isEmpty ? 0 : sessions.count + 1)
            let list = VStack(alignment: .leading, spacing: 2) {
                if !sessions.isEmpty {
                    AgentsSection(agents: store.agents, ports: store.killable)
                }
                ForEach(blocks) { block in
                    switch block {
                    case let .project(_, name, ports):
                        ProjectCard(name: name, ports: ports, store: store,
                                    previewHoverID: previewHoverFirstRow ? ports.first?.id : nil)
                            .padding(.top, 6)
                    case let .section(title, ports):
                        SectionHeader(title: title, count: ports.count)
                        ForEach(ports) { port in
                            PortRow(port: port, store: store)
                                .transition(.asymmetric(insertion: .opacity,
                                                        removal: .opacity.combined(with: .move(edge: .trailing))))
                        }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
            .animation(.snappy(duration: 0.28), value: store.visible.map(\.id))

            if rowCount > 9 {
                ScrollView { list }.frame(height: 420)
            } else {
                list
            }
        }
    }

    private enum Block: Identifiable {
        case project(key: String, name: String, ports: [ListeningPort])
        case section(title: String, ports: [ListeningPort])

        var id: String {
            switch self {
            case let .project(key, _, _): return "project:" + key
            case let .section(title, _): return "section:" + title
            }
        }

        var ports: [ListeningPort] {
            switch self {
            case let .project(_, _, ports), let .section(_, ports): return ports
            }
        }
    }

    /// Projects with two or more rows become cards; the rest stay in flat sections.
    private func makeBlocks() -> [Block] {
        let active = store.killable
        let groups = Dictionary(grouping: active.filter { $0.groupKey != nil }, by: { $0.groupKey! })
            .filter { $0.value.count >= 2 }

        func rank(_ p: ListeningPort) -> Int {
            p.kind == .docker ? 2 : (p.forwardsTo != nil ? 1 : 0)
        }
        let cards: [Block] = groups
            .map { key, ports in
                (ports.map(\.port).min() ?? 0,
                 Block.project(key: key, name: ports[0].groupName ?? key,
                               ports: ports.sorted { (rank($0), $0.port) < (rank($1), $1.port) }))
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)

        let inCards = Set(groups.values.flatMap { $0.map(\.id) })
        let servers = active.filter { $0.kind == .dev && !inCards.contains($0.id) }
        let containers = active.filter { $0.kind == .docker && !inCards.contains($0.id) }
        let system = store.showAll ? store.ports.filter { $0.kind == .system } : []
        let sections: [Block] = [
            .section(title: "Servers", ports: servers),
            .section(title: "Containers", ports: containers),
            .section(title: "System", ports: system),
        ].filter { !$0.ports.isEmpty }
        return cards + sections
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 30))
                .foregroundStyle(.tertiary)
                .symbolRenderingMode(.hierarchical)
            Text("All quiet")
                .font(.system(size: 13, weight: .semibold))
            Text("No dev servers are running.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    Task { await store.stopAll() }
                } label: {
                    Label("Stop all", systemImage: "stop.fill")
                }
                .buttonStyle(CapsuleButtonStyle())
                .disabled(store.killable.isEmpty)

                Spacer()

                if let ip = store.lanIP {
                    Label(ip, systemImage: "wifi")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .help("Your LAN address. Servers marked LAN are reachable at this IP.")
                }

                settingsMenu
            }
            if let loginError {
                Text(loginError).font(.caption).foregroundStyle(.red)
            }
            if let hooksMessage {
                Text(hooksMessage).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var settingsMenu: some View {
        Menu {
            Toggle("Show system ports", isOn: $store.showAll)
            Toggle("Launch at login", isOn: $launchAtLogin)
            Divider()
            agentHooksSection
            Divider()
            Button("Quit DevPorts") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
    }

    /// Hook status per agent, read from their config files each time the menu opens.
    @ViewBuilder
    private var agentHooksSection: some View {
        let statuses = AgentKind.allCases.map { ($0, AgentHooks.status($0)) }.filter { $0.1 != .unavailable }
        Section("Agents") {
            Toggle("Agent notifications", isOn: $agentNotifications)
            Button("Send Test Notification in 5s") {
                hooksMessage = "Test notification in 5 seconds. Switch to another app to check the banner."
                Task {
                    try? await Task.sleep(for: .seconds(5))
                    store.agents.notifier.post(id: "test", agent: .claude, title: "DevPorts test notification",
                                               body: "If you see this as a banner, notifications work.")
                    hooksMessage = nil
                }
            }
            ForEach(statuses, id: \.0) { agent, status in
                Text("\(agent.displayName): \(status == .installed ? "connected" : "not connected")")
            }
            if statuses.contains(where: { $0.1 == .notInstalled }) {
                Button("Set Up Agent Hooks") { runHooks(AgentHooks.installAll) }
            } else if !statuses.isEmpty {
                Button("Update Agent Hooks") { runHooks(AgentHooks.installAll) }
            }
            if statuses.contains(where: { $0.1 == .installed }) {
                Button("Remove Agent Hooks") { runHooks(AgentHooks.uninstallAll) }
            }
        }
    }

    private func runHooks(_ action: () -> String) {
        let message = action()
        hooksMessage = message
        Task {
            try? await Task.sleep(for: .seconds(8))
            if hooksMessage == message { hooksMessage = nil }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginError = nil
        } catch {
            loginError = "Launch at login: \(error.localizedDescription)"
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct SectionHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(spacing: 5) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
            Text(verbatim: "\(count)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(.quaternary))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

// MARK: Row

struct PortRow: View {
    let port: ListeningPort
    let store: PortStore
    /// Inside a project card: shorter titles, no repeated branch for proxies.
    var inProject = false
    @State var hovering = false
    @State private var confirming = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var showQR = false

    private var busy: Bool { store.busy.contains(port.id) }

    var body: some View {
        HStack(spacing: 10) {
            FrameworkTile(port: port)

            VStack(alignment: .leading, spacing: 3) {
                titleLine
                metaLine
                if let error = store.errors[port.id] {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 6)

            if hovering && !confirming && !busy {
                quickActions.transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            portPill
            stopControl
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering ? Color.primary.opacity(0.065) : .clear)
        )
        .opacity(busy ? 0.55 : 1)
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .onTapGesture { if port.framework.isHTTP { Actions.openInBrowser(port) } }
        .help(port.tooltip)
        .contextMenu { contextMenu }
    }

    private var titleLine: some View {
        HStack(spacing: 6) {
            Text(inProject ? port.titleInGroup : port.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if !(hovering && port.folder != nil) {
                badge.transition(.opacity)
            }
        }
    }

    private var badge: some View {
        Text(port.badge)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .foregroundStyle(badgeColor)
                .background(
                    Capsule().fill((port.kind == .system ? Color.secondary : port.framework.style.top).opacity(0.16))
                )
    }

    private var badgeColor: Color {
        if port.kind == .system { return .secondary }
        return colorScheme == .dark ? port.framework.style.top : port.framework.style.bottom
    }

    private var metaLine: some View {
        HStack(spacing: 9) {
            if let c = port.container {
                if let inner = c.internalPort { meta("arrow.right", "\(inner)") }
                meta("clock", Format.dockerUptime(c.status))
            } else if port.kind == .system {
                meta("number", "\(port.pid)")
                meta("gearshape", port.processName)
            } else {
                if let target = port.forwardsTo {
                    meta("arrow.turn.down.right", ":\(target)")
                }
                if let branch = port.branch, port.forwardsTo == nil {
                    meta("arrow.triangle.branch", branch)
                        .frame(maxWidth: 130, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let start = port.startedAt { meta("clock", Format.duration(Date().timeIntervalSince(start))) }
                if let mem = port.memoryBytes { meta("memorychip", Format.memory(mem)) }
                if let cpu = port.cpuPercent, cpu >= 1 {
                    meta("cpu", "\(Int(cpu.rounded()))%")
                        .foregroundStyle(cpu >= 50 ? Color.orange : Color.secondary)
                }
            }
            if port.exposed { lanChip }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func meta(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
            Text(text).monospacedDigit().truncationMode(.middle)
        }
    }

    private var lanChip: some View {
        Button { showQR.toggle() } label: {
            HStack(spacing: 3) {
                Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 8.5, weight: .bold))
                Text("LAN").font(.system(size: 9.5, weight: .bold))
            }
            .foregroundStyle(.orange)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
        }
        .buttonStyle(.plain)
        .help("Reachable from your network. Click for a QR code.")
        .popover(isPresented: $showQR, arrowEdge: .bottom) {
            QRCard(port: port.port)
        }
    }

    private var portPill: some View {
        HStack(spacing: 3) {
            Text(verbatim: ":\(port.port)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
            if port.framework.isHTTP && hovering {
                Image(systemName: "arrow.up.right").font(.system(size: 8.5, weight: .bold))
            }
        }
        .foregroundStyle(port.kind == .system ? Color.secondary : Color.accentColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Capsule().fill((port.kind == .system ? Color.secondary : Color.accentColor).opacity(0.12)))
        .fixedSize()
    }

    private var quickActions: some View {
        HStack(spacing: 0) {
            if let folder = port.folder {
                if let editor = ExternalApp.editor {
                    Button { editor.open(folder) } label: {
                        Image(nsImage: editor.icon).resizable().frame(width: 16, height: 16)
                    }
                    .buttonStyle(IconButtonStyle())
                    .help("Open in \(editor.name)")
                }
                if let terminal = ExternalApp.terminal {
                    Button { terminal.open(folder) } label: {
                        Image(systemName: "terminal.fill")
                    }
                    .buttonStyle(IconButtonStyle())
                    .help("Open in \(terminal.name)")
                }
            }
        }
    }

    @ViewBuilder
    private var stopControl: some View {
        if busy {
            ProgressView().controlSize(.small).frame(width: 24, height: 24)
        } else if confirming {
            HStack(spacing: 4) {
                Button("Kill") {
                    confirming = false
                    Task { await store.stop(port) }
                }
                .buttonStyle(CapsuleButtonStyle(prominent: true))
                Button { confirming = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle())
            }
            .transition(.opacity)
        } else {
            Button {
                if port.kind == .system {
                    withAnimation(.easeOut(duration: 0.15)) { confirming = true }
                } else {
                    Task { await store.stop(port) }
                }
            } label: {
                Image(systemName: "stop.fill").font(.system(size: 9.5, weight: .bold))
            }
            .buttonStyle(IconButtonStyle(hoverTint: .red, restStyle: .tertiary))
            .help(port.kind == .docker ? "docker stop \(port.container?.name ?? "")" : "Stop (SIGTERM, then SIGKILL after 2s)")
        }
    }

    @ViewBuilder
    private var contextMenu: some View {
        if port.framework.isHTTP {
            Button("Open in Browser") { Actions.openInBrowser(port) }
        }
        Button("Copy URL") { Actions.copy("http://localhost:\(port.port)") }
        if port.exposed, let lan = LAN.url(for: port.port) {
            Button("Copy Network URL") { Actions.copy(lan) }
        }
        if let folder = port.folder {
            Divider()
            if let editor = ExternalApp.editor {
                Button("Open in \(editor.name)") { editor.open(folder) }
            }
            if let terminal = ExternalApp.terminal {
                Button("Open in \(terminal.name)") { terminal.open(folder) }
            }
            Button("Reveal in Finder") { Actions.revealInFinder(folder) }
        }
        Divider()
        if let c = port.container {
            Button("Copy Container ID") { Actions.copy(c.id) }
        } else {
            Button("Copy PID") { Actions.copy("\(port.pid)") }
            Button("Copy Command") { Actions.copy(port.command) }
        }
        Divider()
        Button(port.kind == .docker ? "Stop Container" : "Stop") { Task { await store.stop(port) } }
        if port.kind != .docker {
            Button("Force Kill") { Task { await store.stop(port, force: true) } }
        }
    }
}

private struct QRCard: View {
    let port: Int

    var body: some View {
        VStack(spacing: 10) {
            if let url = LAN.url(for: port) {
                if let qr = LAN.qrCode(for: url) {
                    Image(nsImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 160, height: 160)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.white))
                }
                Text(url)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .textSelection(.enabled)
                Text("Scan to open on your phone")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button("Copy URL") { Actions.copy(url) }
                    .buttonStyle(CapsuleButtonStyle(tint: .accentColor))
            } else {
                Text("No network connection").foregroundStyle(.secondary)
            }
        }
        .padding(16)
    }
}

private struct ProjectCard: View {
    let name: String
    let ports: [ListeningPort]
    let store: PortStore
    var previewHoverID: String?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Text(name)
                    .font(.system(size: 12, weight: .bold))
                Text(verbatim: "\(ports.count)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.quaternary))
                Spacer()
                Button {
                    Task { await store.stop(all: ports) }
                } label: {
                    Label("Stop project", systemImage: "stop.fill")
                        .labelStyle(CompactLabelStyle())
                }
                .buttonStyle(CapsuleButtonStyle(compact: true))
                .opacity(hovering ? 1 : 0)
                .help("Stop every server and container in \(name)")
            }
            .padding(.horizontal, 10)
            .padding(.top, 7)
            .padding(.bottom, 1)

            ForEach(ports) { port in
                PortRow(port: port, store: store, inProject: true, hovering: port.id == previewHoverID)
                    .transition(.asymmetric(insertion: .opacity,
                                            removal: .opacity.combined(with: .move(edge: .trailing))))
            }
        }
        .padding(.bottom, 3)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .onAppear { if previewHoverID != nil { hovering = true } }
    }
}

private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 8, weight: .bold))
            configuration.title
        }
    }
}
