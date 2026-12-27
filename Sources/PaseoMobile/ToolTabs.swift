import PaseoCore
import SwiftUI

/// Low-frequency tools live in the conversation list’s existing menu.
struct WorkspaceToolsMenu: View {
    let hostID: UUID?
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        Button("主机概况", systemImage: "desktopcomputer") {
            if let hostID { router.toolsHostID = hostID }
            router.sheet = .overview
        }
        Menu("文件和终端", systemImage: "wrench.and.screwdriver") {
            Button("文件", systemImage: "folder") { open(.files) }
            Button("终端", systemImage: "apple.terminal") { open(.terminal) }
        }
    }

    private func open(_ tool: Router.WorkspaceTool) {
        // Resolve only on tap. Rendering a menu must not sort the host’s full directory.
        if let hostID, let key = router.scope?.projectKey, router.scope?.hostID == hostID,
           let session = store.sessions[hostID],
           let place = WorkspacePlace.recent(session.agents.values.filter { $0.projectKey == key },
                                             hostID: hostID, limit: 1).first {
            router.openTool(tool, at: place)
        } else {
            router.openTool(tool, on: hostID)
        }
    }
}

/// The chosen host, then the default or first enabled host.
@MainActor
func toolsSession(_ store: AppStore, _ router: Router) -> HostSession? {
    if let id = router.toolsHostID, let session = store.sessions[id], store.enabledSessions.contains(where: { $0 === session }) {
        return session
    }
    return store.activeSession ?? store.enabledSessions.first
}

// MARK: - 文件 / 终端

struct WorkspaceToolView: View {
    let kind: Router.WorkspaceTool
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        if let session = toolsSession(store, router) {
            let place = currentPlace(on: session)
            Group {
                if let place {
                    // A different workspace is a fresh browser / terminal list (its own path and cache).
                    switch kind {
                    case .files: FileBrowserView(place: place).id(place.id)
                    case .terminal: TerminalListView(place: place).id(place.id)
                    }
                } else {
                    NavigationStack {
                        ContentUnavailableView {
                            Label("没有可用的工作区", systemImage: "folder.badge.questionmark")
                        } description: {
                            Text(session.isOnline || !session.isOffline
                                 ? "这台主机上还没有会话。新建一个对话后，它的目录会出现在这里。"
                                 : "\(session.host.name) 未连接。")
                        } actions: {
                            Button("新建对话") {
                                router.toolsHostID = session.id
                                router.newConversation = .init(hostID: session.id)
                            }
                            .buttonStyle(.glassProminent)
                        }
                        .toolsChrome(title: title, place: nil)
                    }
                }
            }
            // The most recent workspace is picked once and kept: otherwise every update of the host's
            // conversations re-derived it (flickering the title bar, and jumping to another workspace
            // when a different one became the most recent).
            .onChange(of: place?.id, initial: true) {
                if let place, router.toolsPlace?.hostID != session.id { router.toolsPlace = place }
            }
        } else {
            NavigationStack {
                ContentUnavailableView {
                    Label("没有启用的主机", systemImage: "desktopcomputer")
                } description: {
                    Text("在 设置 › 主机 中启用或添加一台主机。")
                } actions: {
                    Button("管理主机") { router.showsSettings = true }
                        .buttonStyle(.glassProminent)
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { CloseToolButton() }
            }
        }
    }

    private var title: String { kind == .files ? "文件" : "终端" }

    /// The workspace picked (or handed over by a conversation) on this host, else its most recent one.
    private func currentPlace(on session: HostSession) -> WorkspacePlace? {
        if let place = router.toolsPlace, place.hostID == session.id { return place }
        return session.recentPlaces.first
    }
}

private struct CloseToolButton: ToolbarContent {
    @Environment(\.dismiss) private var dismiss

    var body: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) { dismiss() }
        }
    }
}

extension View {
    /// A tool’s title bar, one line: `title` (the workspace's folder, or 概况) with the host's
    /// name as its subtitle, and the system title menu (⌄) holding the workspace and host switchers.
    /// Nothing in it follows the connection, conversation updates or loads, so it never moves.
    func toolsChrome(title: String, place: WorkspacePlace?) -> some View {
        modifier(ToolsChrome(title: title, place: place))
    }
}

private struct ToolsChrome: ViewModifier {
    let title: String
    let place: WorkspacePlace?
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        let session = toolsSession(store, router)
        content
            .navigationTitle(title)
            .navigationSubtitle(session?.host.name ?? "没有主机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { CloseToolButton() }
            .toolbarTitleMenu {
                if let place { WorkspaceMenu(current: place) }
                HostMenu(currentID: session?.id)
            }
    }
}

/// A host's connection as a dot's colour (概况 › 状态).
enum HostStatus: Equatable {
    case connected, connecting, offline, idle

    init(_ connection: AppStore.Connection?) {
        switch connection {
        case .connected: self = .connected
        case .connecting: self = .connecting
        case .disconnected: self = .offline
        case .idle, nil: self = .idle
        }
    }

    var color: Color {
        switch self {
        case .connected: .green
        case .connecting: .orange
        case .offline: .red
        case .idle: .gray
        }
    }
}

func statusColor(_ connection: AppStore.Connection?) -> Color { HostStatus(connection).color }

/// The title menu's hosts: the tool's host (shown with a single host too), and 管理主机….
private struct HostMenu: View {
    let currentID: UUID?
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        let hosts = store.enabledSessions.map { HostChoice(id: $0.id, name: $0.host.name) }
        Section("主机") {
            Picker("主机", selection: Binding(
                get: { currentID },
                set: { id in
                    guard let id, id != currentID else { return }
                    router.toolsHostID = id
                    router.toolsPlace = nil
                })) {
                ForEach(hosts) { host in
                    Text(host.name).tag(Optional(host.id))
                }
            }
            .pickerStyle(.inline)
            Button("管理主机…", systemImage: "server.rack") { router.showsSettings = true }
        }
    }

    private struct HostChoice: Identifiable { let id: UUID; let name: String }
}

/// The title menu's workspaces: the host's conversations' directories, newest first. The menu is
/// built from plain choices (no activity times), so a conversation update that leaves them as they
/// were changes nothing in the bar.
private struct WorkspaceMenu: View {
    let current: WorkspacePlace
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        let recent = store.sessions[current.hostID]?.recentPlaces ?? []
        // A place handed over by a conversation stays listed even when it isn't among the recent ones.
        let places = recent.contains(current) ? recent : [current] + recent
        WorkspaceChoices(choices: places.map(WorkspaceMenuItem.init), currentID: current.id) { id in
            if let place = places.first(where: { $0.id == id }) { router.toolsPlace = place }
        }
        .equatable()
    }
}

private struct WorkspaceMenuItem: Hashable, Identifiable {
    let id: String
    let title: String
    let detail: String

    init(_ place: WorkspacePlace) {
        id = place.id
        title = place.title
        let path = PathDisplay.abbreviated(place.cwd)
        detail = place.branch.map { "\($0) · \(path)" } ?? path
    }
}

private struct WorkspaceChoices: View, @MainActor Equatable {
    let choices: [WorkspaceMenuItem]
    let currentID: String
    let pick: (String) -> Void

    static func == (a: Self, b: Self) -> Bool { a.choices == b.choices && a.currentID == b.currentID }

    var body: some View {
        Section("工作区") {
            ForEach(choices) { choice in
                Button {
                    pick(choice.id)
                } label: {
                    Text(choice.title)
                    Text(choice.detail)
                    if choice.id == currentID { Image(systemName: "checkmark") }
                }
                .accessibilityLabel("\(choice.title)，\(choice.detail)")
            }
        }
    }
}

// MARK: - 主机概况

struct HostOverviewView: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        NavigationStack {
            List {
                if let session = toolsSession(store, router) {
                    UsageEntrySection(session: session).id("usage-\(session.id)")
                    HostOverviewSections(session: session).id(session.id)
                } else {
                    Text("没有启用的主机").foregroundStyle(.secondary)
                }
                Section {
                    NavigationLink { SettingsView(showsDone: false) } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    .id("settings")
                }
            }
            .debugAutoScroll(top: "connection", bottom: "settings")
            .toolsChrome(title: "概况", place: nil)
        }
    }
}

/// The host's connection and conversations, plus its machine stats when the daemon has the
/// `host-overview` plugin (refreshed every 5 s while shown).
private struct HostOverviewSections: View {
    let session: HostSession
    @State private var overview: HostOverview?
    @State private var overviewUnavailable: String?

    var body: some View {
        Section("连接") {
            LabeledContent("状态") {
                HStack(spacing: 6) {
                    Circle().fill(session.isOnline ? .green : statusColor(session.connection)).frame(width: 7, height: 7)
                    Text(connectionText)
                }
            }
            .id("connection")
            if let version = session.server?.version { LabeledContent("守护进程", value: version) }
            if let latency = session.latencyMs { LabeledContent("延迟", value: "\(latency) ms") }
        }
        // Off the shown presence: a short drop neither restarts the poll nor clears what's shown.
        .task(id: session.isOnline) { await poll() }
        HostRoutesSection(hostID: session.id)
        Section("会话") {
            let agents = Array(session.agents.values)
            LabeledContent("进行中", value: "\(agents.filter(\.isRunning).count)")
            LabeledContent("等待处理", value: "\(agents.filter { !$0.pendingPermissions.isEmpty }.count)")
            LabeledContent("全部", value: "\(agents.count)")
        }
        if let overview {
            machine(overview)
        } else if let overviewUnavailable {
            Section("机器") {
                Text(overviewUnavailable).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func machine(_ o: HostOverview) -> some View {
        Section("机器") {
            LabeledContent("主机名", value: o.host.hostname)
            LabeledContent("系统", value: "\(o.host.platform) \(o.host.osRelease) · \(o.host.arch)")
            LabeledContent("运行时间", value: HostOverview.uptime(o.host.uptimeSeconds))
            meter("CPU", fraction: o.cpu.usagePercent / 100,
                  detail: String(format: "%.0f%% · %d 核 · 负载 %@", o.cpu.usagePercent, o.cpu.cores,
                                 o.cpu.loadAverage.prefix(3).map { String(format: "%.2f", $0) }.joined(separator: " ")))
            meter("内存", fraction: HostOverview.fraction(o.memory.usedBytes, of: o.memory.totalBytes),
                  detail: "\(ByteCount.format(Int(o.memory.usedBytes))) / \(ByteCount.format(Int(o.memory.totalBytes)))")
            ForEach(o.disks, id: \.path) { disk in
                meter(disk.role == "root" ? "磁盘" : "Paseo 目录",
                      fraction: HostOverview.fraction(disk.totalBytes - disk.availableBytes, of: disk.totalBytes),
                      detail: "可用 \(ByteCount.format(Int(disk.availableBytes))) / \(ByteCount.format(Int(disk.totalBytes)))")
            }
        }
        if !o.providers.isEmpty {
            Section("智能体") {
                ForEach(o.providers) { provider in
                    LabeledContent(provider.label, value: provider.enabled ? provider.status : "已停用")
                }
            }
        }
        Section("版本") {
            if let daemon = o.versions.daemon { LabeledContent("守护进程", value: daemon) }
            LabeledContent("Node", value: o.versions.node)
        }
    }

    private func meter(_ title: String, fraction: Double, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(detail).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
            ProgressView(value: min(max(fraction, 0), 1))
                .tint(fraction > 0.9 ? .red : fraction > 0.75 ? .orange : .accentColor)
        }
    }

    private var connectionText: String {
        if session.isOnline { return "已连接" }
        return switch session.connection {
        case .connected: "已连接"
        case .connecting: "连接中…"
        case .idle: "未连接"
        case .disconnected(let error): error.map { "已断开：\($0)" } ?? "已断开"
        }
    }

    private func poll() async {
        guard session.isOnline else { return }
        await session.measureLatency()
        while !Task.isCancelled {
            do {
                overview = try await session.hostOverview()
                overviewUnavailable = nil
            } catch {
                guard !Task.isCancelled else { return }
                // Daemons without the plugin: show the basics above and stop asking.
                // A drop mid-poll (not a missing plugin): keep what's shown, try again next round.
                if overview == nil, session.connection == .connected {
                    overviewUnavailable = "这台主机没有提供机器概况（需要 host-overview 插件）。"
                    return
                }
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }
}
