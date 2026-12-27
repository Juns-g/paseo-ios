// Adapted from monocode/mobile/src/features/sessions/{LiveSessions,FinishedSessions,SessionsPage,SessionFilterMenu}.tsx
// (MIT, Copyright (c) 2026 Nick); the project scope from
// monocode-native/mobile/src/features/workspace/{WorkspaceDrawer,ProjectScreen}.tsx (MIT, Copyright (c) 2026 Nick and contributors).
import PaseoCore
import SwiftUI

struct ConversationListView: View {
    /// The iPad sidebar's selection (the detail column follows it); nil on the phone, which pushes.
    var selection: Binding<AgentRef?>? = nil
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(AgentActions.self) private var actions
    @AppStorage(Pref.listGrouping) private var grouping = ListOptions.Grouping.live
    @AppStorage(Pref.listSort) private var sort = ListOptions.Sort.activity
    @AppStorage(Pref.compactList) private var compact = false
    @State private var filter = ListOptions.Filter.all
    /// Only this provider's conversations (a Paseo provider id), as Monocode's per-agent filter.
    @State private var providerFilter: String?
    @State private var query = ""
    @State private var showsAllPinned = false
    @State private var showsExternalChildren = false
    /// The conversation whose "更多" swipe action is showing its options.
    @State private var moreFor: AgentSummary?
    /// Row order frozen while a row's dialog is open, so live activity can't move the row
    /// out from under its popover (running agents re-sort as they work).
    @State private var held: ConversationListSnapshot?
    /// Only one host's conversations (the official sidebar's host filter); empty for all hosts.
    @AppStorage(Pref.listHost) private var hostFilterID = ""
    /// The project the list is scoped to (a `scopedProjectKey`), empty for every project; Monocode's
    /// drawer switches the screen to one project. Restored at launch while that project is listed.
    @AppStorage(Pref.listProject) private var projectScopeID = ""
    @State private var showsProjects = false
    @State private var showsFolders = false
    @State private var searchPresented = false
    @FocusState private var searchFocused: Bool
    var body: some View {
        let renderCache = store.listCache
        let snapshot = renderCache.snapshot(store: store, options: ListOptions(
            grouping: grouping, sort: sort, filter: filter, query: query, provider: providerFilter,
            host: UUID(uuidString: hostFilterID)), projectSelection: projectScopeID)
        let collapsed = store.collapsedSections
        let collapsedFolders = Dictionary(uniqueKeysWithValues: store.enabledSessions.map { ($0.id, $0.local.collapsedSections) })
        let plan = renderCache.plan(for: snapshot, holding: held, collapsed: collapsed, collapsedFolders: collapsedFolders,
                                    pinnedLimit: showsAllPinned ? nil : Self.pinnedPreview,
                                    showsExternalChildren: showsExternalChildren)
        let holder = snapshot.selectionHolder(for: selection?.wrappedValue, in: plan)

        TimelineView(.everyMinute) { context in
            list(highlighting: holder) {
                if !snapshot.isSearching && (snapshot.projects.count > 1 || snapshot.scope != nil) {
                    ProjectStrip(chips: snapshot.chips, selection: $projectScopeID).equatable()
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .selectionDisabled(true)
                }
                ForEach(plan.sections) { block in
                    if block.header == .row {
                        sectionHeader(block)
                            .listRowSeparator(.hidden)
                    } else {
                        Section {
                            sectionRows(block, snapshot: snapshot, now: context.date, holder: holder)
                        } header: {
                            if block.header == .section { sectionHeader(block) }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .refreshable { await store.refresh() }
        }
        .overlay { emptyState(isEmpty: plan.sections.isEmpty, archiveLoaded: snapshot.archiveLoaded) }
        .safeAreaInset(edge: .top, spacing: 0) { ConnectionBanner() }
        .onChange(of: moreFor?.key) { _, key in held = key == nil ? nil : snapshot }
        // Its conversation left (archived elsewhere or its host turned off).
        .onChange(of: moreFor?.ref.map { !snapshot.contains($0) }) { _, gone in if gone == true { moreFor = nil } }
        .searchable(text: $query, isPresented: $searchPresented, placement: .toolbar, prompt: "搜索标题、项目或标签")
        .searchToolbarBehavior(.minimize)
        .searchFocused($searchFocused)
        .onChange(of: router.searchRequests) {
            searchPresented = true
            searchFocused = true
        }
        .navigationTitle(title(snapshot))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu { hostMenu }
        .toolbar { toolbar(snapshot) }
        .toolbar { projectsButton(snapshot) }
        .sheet(isPresented: $showsProjects) {
            NavigationStack {
                ProjectDrawer(projects: snapshot.projects, total: snapshot.projectTotal, scope: snapshot.scope,
                              hostNames: snapshot.hostNames, hostFilter: snapshot.hostFilter) { pickScope($0, current: snapshot.scope) }
            }
            .presentationDetents([.medium, .large])
            .presentationSizing(.form)
        }
        .sheet(isPresented: $showsFolders) {
            NavigationStack {
                AgentFolderBrowser(host: snapshot.hostFilter) { showsFolders = false }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(role: .close) { showsFolders = false }
                        }
                    }
            }
        }
        // ⌘N starts in the scope too.
        .onChange(of: snapshot.scopedProject?.id, initial: true) {
            router.scope = snapshot.scopedProject.map { .init(hostID: $0.hostID, projectKey: $0.projectKey) }
        }
        .onChange(of: router.projectStep) { _, step in
            guard let step else { return }
            router.projectStep = nil
            pickScope(ProjectScope.step(from: snapshot.scope, by: step, in: snapshot.projects), current: snapshot.scope)
        }
        .task(id: filter) {
            if filter == .archived { await store.loadArchived() }
        }
        #if DEBUG
        .task(id: store.activeSession?.agentsAreLive) {
            await presentFromLaunchArguments(first: plan.sections.first(where: { !$0.agents.isEmpty })?.agents.first)
        }
        #endif
    }

    #if DEBUG
    /// Read-only screenshots of the row dialogs: `-PaseoMore first|<id>`, `-PaseoLabel first|<id>`,
    /// `-PaseoRename first|<id>` (with `-PaseoOpen list`, so the session can't change anything).
    private func presentFromLaunchArguments(first: AgentSummary?) async {
        guard store.activeSession?.agentsAreLive == true else { return }
        try? await Task.sleep(for: .seconds(1.5))
        let defaults = UserDefaults.standard
        func agent(_ key: String) -> AgentSummary? {
            guard let value = defaults.string(forKey: key) else { return nil }
            return value == "first" ? first : store.ref(forAgentId: value).flatMap(store.agent)
        }
        if let agent = agent("PaseoMore") { moreFor = agent }
        if let agent = agent("PaseoLabel") { actions.labeling = agent }
        if let agent = agent("PaseoRename") { actions.renaming = agent }
    }
    #endif

    /// With a selection the rows select (and highlight) instead of pushing.
    @ViewBuilder private func list(highlighting holder: AgentRef?, @ViewBuilder _ content: () -> some View) -> some View {
        if let selection {
            List(selection: Binding(get: { holder ?? selection.wrappedValue }, set: { selection.wrappedValue = $0 }), content: content)
        } else {
            List(content: content)
        }
    }

    /// Pinned shows its first few until expanded, so it never pushes the rest off screen.
    private static let pinnedPreview = 5

    private func pickScope(_ id: String?, current: String?) {
        guard id != current else { return }
        Haptics.play(.light)
        withAnimation(.snappy) { projectScopeID = id ?? "" }
    }

    private func title(_ snapshot: ConversationListSnapshot) -> String {
        let base = filter == .all ? "会话" : filter.title
        guard let prefix = snapshot.titlePrefix else { return base }
        return filter == .all ? prefix : "\(prefix) · \(base)"
    }

    @ViewBuilder private func sectionRows(_ block: ListRenderSection, snapshot: ConversationListSnapshot,
                                          now: Date, holder: AgentRef?) -> some View {
        let section = block.section
        let showProject = showsProject(in: section, scoped: snapshot.scope != nil && !snapshot.isSearching)
        ForEach(block.agents, id: \.key) { agent in
            let details = snapshot.rowDetails[agent.key]!
            row(agent, context: AgentRowContext(now: now, providerMark: details.providerMark,
                                               showsPin: section.kind != .pinned && section.kind != .externalChildren && details.isPinned,
                                               showsProject: showProject, hostBadge: details.hostBadge,
                                               subAgents: details.subAgents, memberHint: details.memberHint,
                                               title: details.title, activityDate: Date(timeIntervalSince1970: details.activityAt / 1000)),
                details: details, holdsSelection: agent.ref == holder)
        }
        if section.kind == .pinned && section.agents.count > Self.pinnedPreview {
            Button(showsAllPinned ? "收起" : "显示全部 \(section.agents.count) 个") {
                withAnimation(.snappy) { showsAllPinned.toggle() }
            }
            .font(.subheadline)
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 4, trailing: 16))
            .listRowSeparator(.hidden, edges: .bottom)
        }
    }

    /// `scoped`: the list shows one project's rows (search looks everywhere, so rows say theirs).
    private func showsProject(in section: ListSection, scoped: Bool) -> Bool {
        if scoped { return false }
        switch section.kind {
        case .project, .projectLoose: return false
        case .folder: return section.parentSectionID == nil
        default: return true
        }
    }

    // MARK: Rows

    private func row(_ agent: AgentSummary, context: AgentRowContext, details: ListRowDetails, holdsSelection: Bool) -> some View {
        NavigationLink(value: agent.ref) {
            if compact {
                CompactAgentRow(agent: agent, context: context).equatable()
            } else {
                AgentRow(agent: agent, context: context).equatable()
            }
        }
        .navigationLinkIndicatorVisibility(.hidden)
        // Highlighted for a folded sub-agent that is open: the list sees no change when it's tapped,
        // so the tap opens the parent itself.
        .simultaneousGesture(TapGesture().onEnded { selection?.wrappedValue = agent.ref }, including: holdsSelection ? .all : .subviews)
        // Expanded rows use Mail's proportions; compact rows keep the system's.
        .listRowInsets(compact ? nil : RowMetrics.insets)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !agent.isArchived {
                if agent.isUnread || details.canMarkUnread {
                    Button(agent.isUnread ? "已读" : "未读", systemImage: agent.isUnread ? "envelope.open.fill" : "envelope.badge.fill") {
                        actions.toggleRead(agent)
                    }
                    .tint(.indigo)
                }
                if details.canPin {
                    let pinned = details.isPinned
                    Button(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash.fill" : "pin.fill") {
                        actions.togglePinned(agent)
                    }
                    .tint(Color.accentColor)
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if agent.isArchived {
                Button("取消归档", systemImage: "tray.and.arrow.up.fill") { actions.unarchive(agent) }
                    .tint(.purple)
            } else {
                Button("归档", systemImage: "archivebox.fill", role: .destructive) { actions.archive(agent) }
                    .tint(.purple)
            }
            if !agent.isArchived, store.canEditFolder(of: agent) {
                Button("文件夹", systemImage: "folder") { actions.folderPrompt = .move(agent) }
                    .tint(.indigo)
            }
            Button("更多", systemImage: "ellipsis.circle.fill") { moreFor = agent }
                .tint(.gray)
        }
        .contextMenu { AgentMenuItems(agent: agent, listDetails: details) }
        // Attached to the row, so it pops from the row rather than floating mid-screen.
        .confirmationDialog(details.title, isPresented: Binding(get: { moreFor?.key == agent.key }, set: { if !$0 { moreFor = nil } }),
                            titleVisibility: .visible) {
            AgentFolderMenuItems(agent: agent)
            Button("重命名") { actions.renaming = agent }
            Button("添加标签") { actions.labeling = agent }
            Button("复制 ID") { actions.copyID(agent) }
            Button("在此设备隐藏") { actions.hide(agent) }
            Button("删除…", role: .destructive) { actions.deleting = agent }
        }
    }

    // MARK: Section headers

    @ViewBuilder private func sectionHeader(_ block: ListRenderSection) -> some View {
        if case .folder(let group) = block.section.kind {
            AgentFolderHeader(group: group, collapsed: block.isCollapsed)
        } else if let title = block.title {
            header(block.section, title: title, collapsed: block.isCollapsed)
        }
    }

    private func header(_ section: ListSection, title: String, collapsed: Bool) -> some View {
        let external = section.kind == .externalChildren
        let waiting = external ? section.agents.count { $0.bucket == .needsInput } : 0
        let running = external ? section.agents.count { $0.bucket != .needsInput && ($0.bucket == .running || $0.isRunning) } : 0
        return Button {
            withAnimation(.snappy) {
                if external {
                    showsExternalChildren.toggle()
                } else {
                    store.setCollapsed(!collapsed, section: section.id)
                }
            }
        } label: {
            HStack(spacing: 6) {
                if section.kind == .pinned {
                    Image(systemName: "pin.fill").font(.footnote).foregroundStyle(Color.accentColor)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if external {
                    Text("\(section.agents.count) 个").foregroundStyle(.tertiary)
                    if running > 0 { Text("\(running) 运行中").foregroundStyle(AgentCue.working.color) }
                    if waiting > 0 { Text("\(waiting) 待处理").foregroundStyle(AgentCue.needsInput.color) }
                } else if collapsed {
                    Text("\(section.projectRowCount ?? section.agents.count)")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
            }
            .padding(.top, 2)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title), isEnabled: external)
        .accessibilityValue(Text([collapsed ? "已折叠" : "已展开", "\(section.agents.count) 个",
                                  running > 0 ? "\(running) 运行中" : nil, waiting > 0 ? "\(waiting) 待处理" : nil]
            .compactMap { $0 }.joined(separator: "，")), isEnabled: external)
        .contextMenu {
            // Project sections are per host; the raw key and host come from their members.
            if case .project = section.kind, let first = section.projectAnchor ?? section.agents.first, let host = first.hostID {
                Button("在此项目新建对话", systemImage: "square.and.pencil") {
                    router.newConversation = .init(hostID: host, projectKey: first.projectKey)
                }
                Button("在此设备隐藏此项目", systemImage: "eye.slash") {
                    store.setHidden(true, projectKey: first.projectKey, name: first.projectName, on: host)
                    Haptics.play(.light)
                }
            }
        }
    }

    // MARK: Empty states

    @ViewBuilder private func emptyState(isEmpty: Bool, archiveLoaded: Bool) -> some View {
        if isEmpty {
            if filter == .archived && !archiveLoaded {
                ProgressView()
                    .allowsHitTesting(false)
            } else if !query.isEmpty {
                ContentUnavailableView.search(text: query)
                    .allowsHitTesting(false)
            } else if filter != .all {
                ContentUnavailableView("没有\(filter.title)的会话", systemImage: filter.systemImage)
                    .allowsHitTesting(false)
            } else if let providerFilter {
                ContentUnavailableView("没有 \(ProviderArt.displayName(for: providerFilter)) 的会话", systemImage: "line.3.horizontal.decrease")
                    .allowsHitTesting(false)
            } else if store.enabledSessions.contains(where: { $0.connection == .connected }) {
                ContentUnavailableView {
                    Label("还没有会话", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("新建一个对话，让智能体开始工作。")
                } actions: {
                    Button("新建对话") { router.newConversationInScope() }
                        .buttonStyle(.glassProminent)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Toolbar

    /// The title menu: with one host, switch between hosts; with several enabled, show all of
    /// them together or just one (the official sidebar's host filter).
    @ViewBuilder private var hostMenu: some View {
        Button("切换项目…", systemImage: "folder") { showsProjects = true }
        Divider()
        if store.enabledHosts.count > 1 {
            hostPicker
        } else {
            // One host shown: picking another switches to it (the first disconnects, keeping its cache).
            ForEach(store.hosts) { host in
                Button {
                    store.switchTo(host.id)
                } label: {
                    if host.isEnabled { Label(host.name, systemImage: "checkmark") } else { Text(host.name) }
                }
            }
            if store.hosts.count > 1 {
                Button("同时显示全部主机", systemImage: "square.stack.3d.up") { store.enableAll() }
            }
        }
        Divider()
        Button("管理主机…", systemImage: "server.rack") { router.showsSettings = true }
    }

    private var hostPicker: some View {
        Picker("主机", selection: $hostFilterID) {
            Label("全部主机", systemImage: "square.stack.3d.up").tag("")
            ForEach(store.enabledHosts) { host in
                Label(host.name, systemImage: hostSymbol(store.sessions[host.id]?.connection)).tag(host.id.uuidString)
            }
        }
        .pickerStyle(.inline)
    }

    private func hostSymbol(_ connection: AppStore.Connection?) -> String {
        switch connection {
        case .connected: "desktopcomputer"
        case .disconnected: "exclamationmark.triangle"
        default: "ellipsis.circle"
        }
    }

    @ToolbarContentBuilder private func toolbar(_ snapshot: ConversationListSnapshot) -> some ToolbarContent {
        let isFiltering = filter != .all || providerFilter != nil || snapshot.hostFilter != nil
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("筛选", selection: $filter) {
                    ForEach(ListOptions.Filter.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
                }
                .pickerStyle(.inline)
                if store.enabledHosts.count > 1 || snapshot.hostFilter != nil {
                    hostPicker
                }
                // Monocode's "any agent" picker, shown once there is more than one to pick from.
                if snapshot.providers.count > 1 || providerFilter != nil {
                    Picker("智能体", selection: $providerFilter) {
                        Label("全部智能体", systemImage: "person.2").tag(String?.none)
                        ForEach(snapshot.providers, id: \.self) { id in
                            let identity = ModelReference.mark(provider: id)
                            let name = ProviderArt.displayName(for: id)
                            Label {
                                Text(identity == id.lowercased() ? name : "\(name) (\(id))")
                            } icon: {
                                ProviderMenuIcon.image(for: snapshot.providerMarks[id] ?? identity)
                            }
                            .tag(Optional(id))
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section {
                    Button("会话文件夹", systemImage: "folder") { showsFolders = true }
                    Picker("分组", systemImage: "square.grid.2x2", selection: $grouping) {
                        ForEach(ListOptions.Grouping.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Picker("排序", systemImage: "arrow.up.arrow.down", selection: $sort) {
                        ForEach(ListOptions.Sort.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Toggle("紧凑列表", systemImage: "list.bullet", isOn: $compact)
                }
                Section {
                    WorkspaceToolsMenu(hostID: snapshot.scopedProject?.hostID ?? snapshot.hostFilter)
                    Button("设置", systemImage: "gearshape") { router.showsSettings = true }
                }
            } label: {
                Label("更多", systemImage: isFiltering ? "line.3.horizontal.decrease" : "ellipsis")
                    .foregroundStyle(isFiltering ? Color.accentColor : .primary)
            }
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button("新建对话", systemImage: "square.and.pencil") {
                // In a project's scope it starts there (its host and project preselected).
                if let project = snapshot.scopedProject {
                    router.newConversation = .init(hostID: project.hostID, projectKey: project.projectKey)
                } else {
                    router.newConversation = .init(hostID: snapshot.hostFilter)
                }
            }
            .buttonStyle(.glassProminent)
        }
    }

    /// The drawer's button, leading as Monocode's menu button: its dot says another project has
    /// something waiting or unread.
    @ToolbarContentBuilder private func projectsButton(_ snapshot: ConversationListSnapshot) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showsProjects = true
            } label: {
                Image(systemName: snapshot.scope == nil ? "folder" : "folder.fill")
                    .overlay(alignment: .topTrailing) {
                        if snapshot.hasOtherProjectAttention {
                            UnreadDot().offset(x: 4, y: -3)
                        }
                    }
            }
            .accessibilityLabel("项目和文件夹")
        }
    }
}
