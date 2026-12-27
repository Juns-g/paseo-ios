import PaseoCore
import PaseoLiveActivity
import SwiftUI

@main
struct PaseoApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = AppStore.app
    @State private var router = Router()
    @State private var actions = AgentActions()
    @State private var cloudSync = CloudSync(cloud: NSUbiquitousKeyValueStore.default, settingKeys: Pref.synced)
    @AppStorage(Pref.theme) private var theme = ThemeChoice.system
    @AppStorage(Pref.conversationFontSize) private var fontSize = 17.0
    @AppStorage(Pref.autoReconnect) private var autoReconnect = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var handoff = BackgroundHandoff()

    init() {
        Pref.migrate()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(router)
                .environment(actions)
                .environment(cloudSync)
                .environment(\.conversationFontSize, fontSize)
                .preferredColorScheme(theme.colorScheme)
                .modifier(AgentActionPrompts(actions: actions))
                .task {
                    actions.store = store
                    store.autoReconnect = autoReconnect
                    applyLaunchArguments()
                    store.start()
                    // Automated (DEBUG) launches never touch the user's iCloud.
                    if store.allowsMutations {
                        cloudSync.onHostsChanged = { store.adoptSyncedHosts($0) }
                        cloudSync.start()
                    }
                    restoreLastPlace()
                    PushCenter.shared.start(store: store, router: router)
                    LiveActivityCenter.shared.start(store: store)
                    UsageCenter.shared.start(store: store)
                }
                // A Live Activity's tap: `paseo://agent/<hostID>/<agentId>`.
                .onOpenURL { url in
                    if let link = AgentLink.parse(url), let hostID = UUID(uuidString: link.hostID) {
                        router.open(AgentRef(hostID: hostID, agentId: link.agentId))
                    }
                }
                .onChange(of: autoReconnect) { store.autoReconnect = autoReconnect }
        }
        // Hardware keyboard (and the iPad menu bar): ⌘N, ⌘, ⌘F, ⌘. (stop). ⌘↩ sends from the composer.
        // Stop is not on Esc: from a sheet without a cancel button, Esc would fall through to it.
        .commands { PaseoCommands(store: store, router: router) }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                handoff.cancel()
                store.didBecomeActive()
                PushCenter.shared.resume()
                LiveActivityCenter.shared.resume()
            case .background:
                handoff.begin(store)
            default: break
            }
        }
    }

    /// Cold launch: reopen the conversation last opened (the most recent across hosts) once the list
    /// has loaded it and it isn't archived. Gives up after a few seconds, or when the user went elsewhere.
    private func restoreLastPlace() {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "PaseoOpen") != nil { return }
        #endif
        guard let last = LastPlaceStore.latest(among: store.hosts.map(\.id)) else { return }
        let ref = AgentRef(hostID: last.hostID, agentId: last.place.agentId)
        Task {
            for _ in 0..<12 {
                guard router.path.isEmpty, !router.showsSettings, router.newConversation == nil else { return }
                if let agent = store.agent(ref),
                   last.place.isOpenable(lookup: { _ in (true, agent.isArchived) }) {
                    router.open(ref)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// DEBUG-only screen shortcuts for automated screenshots:
    /// `-PaseoOpen list|settings|new|files|terminal|more|agent:<id>`. Any of them makes the session read-only,
    /// so automation can never change real agents (not even by marking one read).
    private func applyLaunchArguments() {
        #if DEBUG
        let defaults = UserDefaults.standard
        guard let target = defaults.string(forKey: "PaseoOpen") else { return }
        store.allowsMutations = false
        // Simulator screenshots: a direct host added on the spot (the session is already read-only).
        if store.hosts.isEmpty, let host = defaults.string(forKey: "PaseoHost") {
            Task { _ = try? await store.addHost(input: host, name: "模拟器测试主机") }
        }
        if defaults.bool(forKey: "PaseoFlapConnection") {
            Task {
                try? await Task.sleep(for: .seconds(4))
                for session in store.sessions.values { session.debugFlapConnection() }
            }
        }
        switch target {
        case "settings": router.showsSettings = true
        case "new": router.newConversation = .init()
        case "files": router.tab = .files
        case "terminal": router.tab = .terminal
        case "more": router.tab = .more
        case let agent where agent.hasPrefix("agent:"):
            openFromLaunchArgument(String(agent.dropFirst(6)))
        default: break
        }
        #endif
    }

    #if DEBUG
    /// `agent:<id>` opens the conversation on whichever host has it (its cached list loads at once,
    /// a host still connecting is waited on up to 20 s, then the default host); `agent:<host>:<id>`
    /// names the host (its name or list badge, any case).
    private func openFromLaunchArgument(_ value: String) {
        if let split = value.lastIndex(of: ":") {
            let name = value[..<split].lowercased()
            let id = String(value[value.index(after: split)...])
            let badges = store.hostBadges
            if let host = store.hosts.first(where: { $0.name.lowercased() == name || badges[$0.id]?.lowercased() == name }) {
                router.open(AgentRef(hostID: host.id, agentId: id))
            }
            return
        }
        Task {
            for _ in 0..<40 {
                if let ref = store.ref(forAgentId: value) {
                    router.open(ref)
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            if let host = store.activeHostID { router.open(AgentRef(hostID: host, agentId: value)) }
        }
    }
    #endif
}

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        if store.hosts.isEmpty {
            NavigationStack { ConnectView(isOnboarding: true) }
        } else {
            // Four tabs, as MoRemote's shell: conversations, files, terminals, and the host overview with
            // settings. The system's TabView: a bottom tab bar on iPhone; on iPad it adapts to a tab bar
            // or a sidebar (`sidebarAdaptable`).
            TabView(selection: $router.tab) {
                Tab("对话", systemImage: "bubble.left.and.bubble.right", value: Router.Tab.chats) { ChatsRoot() }
                Tab("文件", systemImage: "folder", value: Router.Tab.files) { ToolsTab(kind: .files) }
                Tab("终端", systemImage: "apple.terminal", value: Router.Tab.terminal) { ToolsTab(kind: .terminal) }
                Tab("更多", systemImage: "square.grid.2x2", value: Router.Tab.more) { MoreTab() }
            }
            .tabViewStyle(.sidebarAdaptable)
            .sheet(isPresented: $router.showsSettings) {
                NavigationStack { SettingsView() }
                    .presentationSizing(.form)
            }
            .sheet(item: $router.newConversation) { request in
                NavigationStack { NewConversationView(request: request) }
                    .presentationSizing(.page)
            }
        }
    }
}

/// The regular and compact navigation containers share the same conversation history.
private struct ChatsRoot: View {
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular { SplitRoot() }
        else { CompactChatsRoot() }
    }
}

/// At a fold the newly mounted stack can publish an empty path before its destinations
/// exist. Mount it first and then present the shared history. Discard teardown writes.
private struct CompactChatsRoot: View {
    @Environment(Router.self) private var router
    @State private var presented: [AgentRef] = []
    @State private var mounted = false

    var body: some View {
        NavigationStack(path: Binding(get: { presented }, set: { next in
            guard mounted, next != presented else { return }
            presented = next
            router.path = next
        })) {
            ConversationListView()
                .navigationDestination(for: AgentRef.self) { ConversationView(ref: $0) }
        }
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            presented = router.path
            mounted = true
        }
        .onChange(of: router.path) { _, path in
            if mounted, presented != path { presented = path }
        }
        .onDisappear { mounted = false }
    }
}

/// Show the list beside the active thread on unfolded phones and wide iPad windows.
private struct SplitRoot: View {
    @Environment(Router.self) private var router

    var body: some View {
        @Bindable var router = router
        NavigationSplitView(columnVisibility: $router.columnVisibility) {
            // SwiftUI clears List selection while it dismantles the sidebar on a fold.
            // Only a real row choice can replace the shared navigation path.
            ConversationListView(selection: Binding(
                get: { router.selection },
                set: { if let ref = $0, ref != router.selection { router.open(ref) } }))
                .navigationSplitViewColumnWidth(min: 250, ideal: 286, max: 380)
        } detail: {
            NavigationStack {
                if let ref = router.selection {
                    // A fresh view per conversation: its timeline opens and closes with it.
                    ConversationView(ref: ref).id(ref)
                } else {
                    NoConversationSelected()
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(\.isSplitLayout, true)
        // On unfolding, show both panes. A subsequent manual hide stays in effect.
        .onAppear { router.columnVisibility = .all }
    }
}

/// The detail column before a conversation is picked, in the empty-session style of 新建对话.
private struct NoConversationSelected: View {
    @Environment(Router.self) private var router

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 6)
            Text("选择一个对话")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
            Button("新建对话", systemImage: "square.and.pencil") { router.newConversationInScope() }
                .buttonStyle(.glass)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Menu-bar commands with their shortcuts. They act on the open conversation where one applies.
private struct PaseoCommands: Commands {
    let store: AppStore
    let router: Router

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建对话") { router.newConversationInScope() }
                .keyboardShortcut("n")
        }
        CommandGroup(replacing: .appSettings) {
            Button("设置…") { router.showsSettings = true }
                .keyboardShortcut(",")
        }
        CommandMenu("会话") {
            Button("搜索会话") { router.focusSearch() }
                .keyboardShortcut("f")
            Button("上一个项目") { router.projectStep = -1 }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("下一个项目") { router.projectStep = 1 }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("停止当前回合") { stop() }
                .keyboardShortcut(".")
                .disabled(running == nil)
        }
    }

    /// The open conversation while its turn runs.
    private var running: AgentRef? {
        router.selection.flatMap { ref in store.agent(ref)?.isRunning == true ? ref : nil }
    }

    private func stop() {
        guard let ref = running else { return }
        Haptics.play(.warning)
        Task { try? await store.cancel(ref) }
    }
}
