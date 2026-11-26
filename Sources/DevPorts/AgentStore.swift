import AppKit
import Foundation
import Observation
import UserNotifications

/// Agent sessions reported by hooks, kept in sync with the files in `AgentEvents.directory`.
@Observable
@MainActor
final class AgentStore {
    private(set) var sessions: [AgentSession] = []

    @ObservationIgnored private var source: DispatchSourceFileSystemObject?
    @ObservationIgnored private var known: [String: AgentSession] = [:]
    @ObservationIgnored private var primed = false
    @ObservationIgnored let notifier = AgentNotifier()

    static let notificationsKey = "agentNotifications"

    var needingInput: Int { sessions.filter { $0.state == .needsInput }.count }

    init() {
        notifier.onOpen = { [weak self] id in
            self?.sessions.first { $0.id == id }?.focus()
        }
        reload()
        watch()
        // Liveness sweep (agents can die without a SessionEnd) and fresh elapsed times.
        Task { [weak self] in
            while let self {
                try? await Task.sleep(for: .seconds(5))
                self.reload()
            }
        }
    }

    func reload() {
        let (reconciled, corrected) = reconcile(AgentEvents.loadAll())
        let loaded = reconciled.sorted {
            ($0.state.priority, -$0.stateSince.timeIntervalSince1970) < ($1.state.priority, -$1.stateSince.timeIntervalSince1970)
        }
        if primed {
            for session in loaded {
                // A correction that drops a stale state is not news: just take down its notification.
                if corrected.contains(session.id) && session.state != .needsInput {
                    notifier.clear(id: session.id)
                    continue
                }
                notifyIfNeeded(old: known[session.id], new: session)
            }
        }
        known = Dictionary(loaded.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        primed = true
        if loaded != sessions { sessions = loaded }
    }

    /// Applies `AgentReconcile` and writes corrections back, so the next hook starts from them.
    private func reconcile(_ input: [AgentSession]) -> ([AgentSession], Set<String>) {
        let now = Date()
        var sessions = input
        var table: [AgentProcesses.Process] = []
        if sessions.contains(where: { $0.agent == .codex }) {
            table = AgentProcesses.all()
            sessions = matchCodexTabs(sessions, clients: AgentProcesses.codexClients(in: table), now: now)
        }
        // Codex runs approved commands from its shared service (the hook's `pid`), in the session's folder.
        let services = Set(sessions.filter { $0.agent == .codex && $0.state == .needsInput }.compactMap(\.pid))
        let commands = AgentProcesses.newestCommands(under: services, in: table)

        var corrected = Set<String>()
        let result = sessions.map { session -> AgentSession in
            guard let pid = session.pid else { return session }
            let claude = session.agent == .claude ? AgentReconcile.claudeStatus(pid: pid) : nil
            let command = session.agent == .codex ? commands[session.cwd] : nil
            guard let fixed = AgentReconcile.correct(session, now: now, claude: claude, newestCommand: command),
                  AgentEvents.replace(session, with: fixed) else { return session }
            corrected.insert(session.id)
            return fixed
        }
        return (result, corrected)
    }

    /// Codex sessions have no process of their own to watch (see `AgentSession.clientPid`), so each
    /// is bound to the terminal tab that shows it, found through Codex's logs (`CodexLogs`). A bound
    /// session lives as long as its tab. A tab shows one session at a time (/new moves it on), so
    /// only the latest session per tab is kept. Until a session can be bound (nothing rendered yet),
    /// it stays while a Codex tab is open in its folder.
    private func matchCodexTabs(_ sessions: [AgentSession], clients: [AgentProcesses.CodexClient], now: Date) -> [AgentSession] {
        let tabs = Dictionary(clients.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let desktopApp = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").isEmpty
        var result = sessions.filter { $0.agent != .codex }
        var kept: [AgentSession] = []

        for original in sessions where original.agent == .codex {
            var s = original
            if s.clientPid == nil, let pid = CodexLogs.tab(for: s.sessionId) {
                guard let tab = tabs[pid] else {
                    AgentEvents.remove(s)  // the tab that showed it is closed
                    continue
                }
                var bound = s
                bound.clientPid = tab.pid
                bound.hostApp = tab.env["__CFBundleIdentifier"]
                bound.termProgram = tab.env["TERM_PROGRAM"]
                bound.itermSession = tab.env["ITERM_SESSION_ID"]
                bound.tmuxPane = tab.env["TMUX_PANE"]
                if AgentEvents.replace(s, with: bound) { s = bound }
            }
            if s.clientPid == nil {
                let tabInFolder = clients.contains { $0.cwd == s.cwd || $0.argv.contains(s.cwd) }
                let desktopSession = desktopApp && now.timeIntervalSince(s.updatedAt) < 3600
                guard tabInFolder || desktopSession else {
                    AgentEvents.remove(s)
                    continue
                }
            }
            kept.append(s)
        }

        for (_, group) in Dictionary(grouping: kept, by: { $0.clientPid.map { "tab:\($0)" } ?? "session:\($0.id)" }) {
            let ordered = group.sorted { $0.updatedAt > $1.updatedAt }
            result.append(ordered[0])
            ordered.dropFirst().forEach(AgentEvents.remove)
        }
        return result
    }

    func dismiss(_ session: AgentSession) {
        AgentEvents.remove(session)
        reload()
    }

    private func notifyIfNeeded(old: AgentSession?, new: AgentSession) {
        guard UserDefaults.standard.object(forKey: Self.notificationsKey) as? Bool ?? true else { return }
        guard old?.state != new.state || (new.state == .needsInput && old?.message != new.message) else { return }
        let project = new.projectName
        switch new.state {
        case .needsInput:
            notifier.post(id: new.id, agent: new.agent, title: "\(new.agent.displayName) needs you · \(project)",
                          body: new.message ?? "Waiting for your input")
        case .ready:
            // Every finished turn, except one you cancelled yourself (you are at the terminal then).
            guard old?.state == .working || old?.state == .needsInput, new.message != "Interrupted" else { return }
            let turn = new.stateSince.timeIntervalSince(new.turnStartedAt ?? new.stateSince)
            notifier.post(id: new.id, agent: new.agent, title: "\(new.agent.displayName) is done · \(project)",
                          body: new.message ?? "Finished in \(Format.duration(turn))")
        case .working, .idle:
            notifier.clear(id: new.id)
        }
    }

    /// Reload as soon as a hook writes, renames or deletes a file in the folder.
    private func watch() {
        let dir = AgentEvents.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.reload() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        self.source = source
    }
}

extension AgentSession {
    /// Same key `Grouping` gives dev servers, so a session can be matched to its project's ports.
    var projectKey: String {
        ProjectInfo.gitGroup(for: cwd)?.key ?? ProjectInfo.root(for: cwd) ?? cwd
    }

    var projectName: String {
        ProjectInfo.gitGroup(for: cwd)?.name
            ?? (ProjectInfo.root(for: cwd) ?? cwd).components(separatedBy: "/").last ?? cwd
    }

    var folder: String { ProjectInfo.root(for: cwd) ?? cwd }

    /// Brings the terminal (or editor) running this session to the front.
    /// For now this activates the app; picking the exact tab or pane is not done yet.
    @MainActor
    func focus() {
        if let bundleID = hostApp,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate()
            return
        }
        ExternalApp.terminal?.open(folder)
    }
}

/// Posts macOS notifications. Only works from the .app bundle: a bare binary has no bundle ID,
/// and UNUserNotificationCenter crashes without one.
@MainActor
final class AgentNotifier: NSObject, UNUserNotificationCenterDelegate {
    var onOpen: ((String) -> Void)?
    private let center: UNUserNotificationCenter?
    /// Session ID -> identifier of its last notification.
    private var delivered: [String: String] = [:]

    override init() {
        center = Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
        super.init()
        center?.delegate = self
    }

    func post(id: String, agent: AgentKind, title: String, body: String) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = ["session": id]
        content.threadIdentifier = id
        content.sound = .default
        if let attachment = iconAttachment(agent) { content.attachments = [attachment] }
        // A fresh identifier each time: reusing one replaces the old notification silently,
        // without a banner. Remove the previous one ourselves to keep one per session.
        clear(id: id)
        let identifier = "\(id)#\(UUID().uuidString)"
        delivered[id] = identifier
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            center.add(request)
        }
    }

    /// The agent's app icon as a thumbnail. The system moves attachment files into its own
    /// store, so a fresh copy is written for each notification.
    private func iconAttachment(_ agent: AgentKind) -> UNNotificationAttachment? {
        guard let icon = agent.appIcon,
              let tiff = icon.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("devports-\(agent.rawValue)-\(UUID().uuidString).png")
        guard (try? png.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: agent.rawValue, url: file)
    }

    /// `DevPorts --notification-settings`: what macOS allows this app, for debugging missing banners.
    /// Run it from inside the .app bundle, the bare binary has no bundle ID.
    nonisolated static func printSettings() {
        guard Bundle.main.bundleIdentifier != nil else {
            print("Run the binary inside DevPorts.app, a bare binary has no bundle ID.")
            return
        }
        let done = DispatchSemaphore(value: 0)
        UNUserNotificationCenter.current().getNotificationSettings { s in
            func name(_ v: UNNotificationSetting) -> String {
                switch v {
                case .enabled: return "enabled"
                case .disabled: return "disabled"
                default: return "not supported"
                }
            }
            let auth: String = switch s.authorizationStatus {
            case .authorized: "authorized"
            case .denied: "denied"
            case .notDetermined: "not asked yet"
            case .provisional: "provisional (quiet, Notification Center only)"
            default: "other"
            }
            let style: String = switch s.alertStyle {
            case .none: "none (no banners)"
            case .banner: "banners"
            case .alert: "alerts"
            @unknown default: "unknown"
            }
            print("authorization:       \(auth)")
            print("alert style:         \(style)")
            print("sound:               \(name(s.soundSetting))")
            print("notification center: \(name(s.notificationCenterSetting))")
            print("time sensitive:      \(name(s.timeSensitiveSetting))")
            done.signal()
        }
        done.wait()
        UNUserNotificationCenter.current().getDeliveredNotifications { list in
            print("delivered (in Notification Center): \(list.count)")
            for n in list.sorted(by: { $0.date > $1.date }).prefix(8) {
                print("  \(n.date.formatted(date: .omitted, time: .standard))  \(n.request.content.title)  |  \(n.request.content.body.prefix(40))")
            }
            done.signal()
        }
        done.wait()
    }

    func clear(id: String) {
        guard let identifier = delivered.removeValue(forKey: id) else { return }
        center?.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["session"] as? String
        Task { @MainActor in
            if let id { self.onOpen?(id) }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
