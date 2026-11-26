import AppKit
import SwiftUI

extension AgentKind {
    /// Desktop apps whose icon stands for the agent (the Codex app ships as "ChatGPT.app").
    private var bundleIDs: [String] {
        switch self {
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .codex: return ["com.openai.codex", "com.openai.chat"]
        }
    }

    @MainActor private static var iconCache: [AgentKind: NSImage?] = [:]

    /// The installed app's icon, or nil (the tile then falls back to a monogram).
    @MainActor
    var appIcon: NSImage? {
        if let cached = Self.iconCache[self] { return cached }
        let icon = bundleIDs.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        Self.iconCache[self] = icon
        return icon
    }

    var style: Framework.Style {
        switch self {
        case .claude: return .init(monogram: "C", top: Color(hex: 0xE59A7A), bottom: Color(hex: 0xC15F3C))
        case .codex: return .init(monogram: "Cx", top: Color(hex: 0x9CA3AF), bottom: Color(hex: 0x27272A))
        }
    }
}

extension AgentState {
    var label: String {
        switch self {
        case .working: return "Working"
        case .needsInput: return "Needs you"
        case .ready: return "Ready"
        case .idle: return "Idle"
        }
    }

    var color: Color {
        switch self {
        case .working: return .blue
        case .needsInput: return .orange
        case .ready: return .green
        case .idle: return .secondary
        }
    }
}

struct AgentsSection: View {
    let agents: AgentStore
    let ports: [ListeningPort]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AgentSectionHeader(count: agents.sessions.count, waiting: agents.needingInput)
            ForEach(agents.sessions) { session in
                let key = session.projectKey
                AgentRow(session: session, ports: ports.filter { $0.groupKey == key }, agents: agents)
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.28), value: agents.sessions.map { "\($0.id)\($0.state)" })
    }
}

private struct AgentSectionHeader: View {
    let count: Int
    let waiting: Int

    var body: some View {
        HStack(spacing: 5) {
            Text("AGENTS")
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
            Text(verbatim: "\(count)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(.quaternary))
            if waiting > 0 {
                Text(verbatim: "\(waiting) waiting")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 2)
    }
}

struct AgentRow: View {
    let session: AgentSession
    /// Servers and containers in the same project.
    let ports: [ListeningPort]
    let agents: AgentStore
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            AgentTile(agent: session.agent)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.projectName)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(session.agent.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .foregroundStyle(colorScheme == .dark ? session.agent.style.top : session.agent.style.bottom)
                        .background(Capsule().fill(session.agent.style.top.opacity(0.16)))
                }
                metaLine
            }
            .layoutPriority(1)

            Spacer(minLength: 6)

            StatePill(state: session.state)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(hovering ? Color.primary.opacity(0.065) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
        .onTapGesture { session.focus() }
        .help(tooltip)
        .contextMenu { contextMenu }
    }

    private var metaLine: some View {
        HStack(spacing: 9) {
            if let message = session.message, session.state == .needsInput || session.state == .ready {
                Text(message)
                    .foregroundStyle(session.state == .needsInput ? Color.orange : Color.secondary)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
            meta("clock", Format.duration(Date().timeIntervalSince(session.stateSince)))
            if !ports.isEmpty {
                meta("network", ports.prefix(3).map { ":\($0.port)" }.joined(separator: " "))
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func meta(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
            Text(text).monospacedDigit()
        }
        .fixedSize()
    }

    private var tooltip: String {
        var lines = [session.cwd, "\(session.state.label) for \(Format.duration(Date().timeIntervalSince(session.stateSince)))"]
        if let message = session.message { lines.append(message) }
        lines.append("Click to bring its terminal forward")
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Show Terminal") { session.focus() }
        if let editor = ExternalApp.editor {
            Button("Open in \(editor.name)") { editor.open(session.folder) }
        }
        Button("Reveal in Finder") { Actions.revealInFinder(session.folder) }
        Divider()
        Button("Copy Session ID") { Actions.copy(session.sessionId) }
        Divider()
        Button("Dismiss") { agents.dismiss(session) }
    }
}

private struct AgentTile: View {
    let agent: AgentKind

    var body: some View {
        if let icon = agent.appIcon {
            // macOS icons carry a transparent margin; scale it away so the tile matches the 32pt framework tiles.
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 38, height: 38)
                .frame(width: 32, height: 32)
        } else {
            monogram
        }
    }

    private var monogram: some View {
        let style = agent.style
        return RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(LinearGradient(colors: [style.top, style.bottom], startPoint: .top, endPoint: .bottom))
            .overlay {
                Text(style.monogram)
                    .font(.system(size: style.monogram.count > 1 ? 11 : 14, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.25), radius: 0.5, y: 0.5)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            }
            .frame(width: 32, height: 32)
    }
}

private struct StatePill: View {
    let state: AgentState

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 8.5, weight: .bold))
                .symbolEffect(.pulse, isActive: state == .working)
            Text(state.label)
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(state.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(state.color.opacity(0.13)))
        .fixedSize()
    }

    private var icon: String {
        switch state {
        case .working: return "circle.fill"
        case .needsInput: return "hand.raised.fill"
        case .ready: return "checkmark"
        case .idle: return "moon.fill"
        }
    }
}
