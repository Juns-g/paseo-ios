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
    /// The conversation whose "更多" swipe action is showing its options.
    @State private var moreFor: AgentSummary?
    /// Row order frozen while a row's dialog is open, so live activity can't move the row
    /// out from under its popover (running agents re-sort as they work).
    @State private var held: [ListSection]?
    /// Only one host's conversations (the official sidebar's host filter); empty for all hosts.
    @AppStorage(Pref.listHost) private var hostFilterID = ""
    /// The project the list is scoped to (a `scopedProjectKey`), empty for every project; Monocode's
    /// drawer switches the screen to one project. Restored at launch while that project is listed.
    @AppStorage(Pref.listProject) private var projectScopeID = ""
    @State private var showsProjects = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let projects = projects
        let scope = ProjectScope.resolve(projectScopeID, in: projects)
        let sections = sections
        let badges = rowBadges
        let family = store.subAgents
        // What each row holds, as the list folded it (sub-agents, and the rest of a workspace).
        let folded = ListArrangement.family(listSource, options: listOptions)
        let holder = selectionHolder(in: sections, folded: folded)
        TimelineView(.everyMinute) { context in
            list(highlighting: holder) {
                ForEach(Array(sections.enumerated()).filter {
                    $0.element.parentSectionID.map { !store.collapsedSections.contains($0) } ?? true
                }, id: \.element.id) { index, section in
                    Section {
                        if !isCollapsed(section) {
                            ForEach(visibleAgents(in: section), id: \.key) { agent in
                                row(agent, context: AgentRowContext(
                                    now: context.date,
                                    showsPin: section.kind != .pinned && store.isPinned(agent),
                                    showsProject: showsProject(in: section, scoped: scope != nil && !isSearching),
                                    hostBadge: agent.hostID.flatMap { badges[$0] },
                                    subAgents: folded.rollup(of: agent),
                                    parentTitle: family.parent(of: agent)?.displayTitle), holdsSelection: agent.ref == holder)
                            }
                            if section.kind == .pinned && section.agents.count > Self.pinnedPreview {
                                Button(showsAllPinned ? "收起" : "显示全部 \(section.agents.count) 个") {
                                    withAnimation(.snappy) { showsAllPinned.toggle() }
                                }
                                .font(.subheadline)
                                // Breathing room above (it follows a row) and little below (the next
                                // section's header already adds its own).
                                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 4, trailing: 16))
                                .listRowSeparator(.hidden, edges: .bottom)
                            }
                        }
                    } header: {
                        if case .folder(let folder) = section.kind {
                            AgentFolderHeader(group: folder)
                        } else if let title = ListArrangement.headerTitle(at: index, in: sections) {
                            header(section, title: title)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .overlay { emptyState(isEmpty: sections.isEmpty) }
        .animation(.snappy, value: store.collapsedSections)
        .onChange(of: moreFor?.key) { _, key in held = key == nil ? nil : arrangedSections }
        // Its conversation left (archived elsewhere, its host turned off): close the dialog, unfreeze.
        .onChange(of: moreForIsGone) { _, gone in if gone { moreFor = nil } }
        .refreshable { await store.refresh() }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索标题、项目或标签")
        .searchFocused($searchFocused)
        .onChange(of: router.searchRequests) { searchFocused = true }
        // Over the rows, not above them: a host dropping never moves the list.
        .overlay(alignment: .top) { ConnectionBanner() }
        // The project rail across the top, as a bar (rows blur under it); search looks through every
        // project, so it steps aside then.
        .safeAreaBar(edge: .top, spacing: 0) {
            if !isSearching && (projects.count > 1 || scope != nil) {
                ProjectStrip(projects: projects, scope: scope) { pickScope($0) }
            }
        }
        // No subtitle under the large title (it sat on top of it); a host filter names the host instead.
        .navigationTitle(title)
        .toolbarTitleMenu { hostMenu }
        .toolbar { toolbar }
        .toolbar { projectsButton(projects: projects, scope: scope) }
        .sheet(isPresented: $showsProjects) {
            NavigationStack {
                ProjectDrawer(projects: projects, total: projects.reduce(0) { $0 + $1.count }, scope: scope,
                              hostNames: hostFilter == nil ? store.hostNames : [:]) { pickScope($0) }
            }
            .presentationDetents([.medium, .large])
            .presentationSizing(.form)
        }
        // ⌘N starts in the scope too.
        .onChange(of: scopedProject(scope, in: projects)?.id, initial: true) {
            let project = scopedProject(scope, in: projects)
            router.scope = project.map { .init(hostID: $0.hostID, projectKey: $0.projectKey) }
        }
        .onChange(of: router.projectStep) { _, step in
            guard let step else { return }
            router.projectStep = nil
            pickScope(ProjectScope.step(from: scope, by: step, in: projects))
        }
        .task(id: filter) {
            if filter == .archived { await store.loadArchived() }
        }
        #if DEBUG
        .task(id: store.activeSession?.agentsAreLive) { await presentFromLaunchArguments() }
        #endif
    }

    #if DEBUG
    /// Read-only screenshots of the row dialogs: `-PaseoMore first|<id>`, `-PaseoLabel first|<id>`,
    /// `-PaseoRename first|<id>` (with `-PaseoOpen list`, so the session can't change anything).
    private func presentFromLaunchArguments() async {
        guard store.activeSession?.agentsAreLive == true else { return }
        try? await Task.sleep(for: .seconds(1.5))
        let defaults = UserDefaults.standard
        let first = sections.first.flatMap { visibleAgents(in: $0).first }
        func agent(_ key: String) -> AgentSummary? {
            guard let value = defaults.string(forKey: key) else { return nil }
            return value == "first" ? first : store.ref(forAgentId: value).flatMap(store.agent)
        }
        if let agent = agent("PaseoMore") { moreFor = agent }
        if let agent = agent("PaseoLabel") { actions.labeling = agent }
        if let agent = agent("PaseoRename") { actions.renaming = agent }
    }
    #endif

    /// The row standing for the open conversation when that conversation isn't a row itself: a
    /// conversation folded under another row (its parent, its workspace's lead, or theirs) highlights
    /// that row, so the sidebar shows where you are.
    private func selectionHolder(in sections: [ListSection], folded: SubAgentFamily) -> AgentRef? {
        guard let ref = selection?.wrappedValue, var agent = store.agent(ref) else { return nil }
        let rows = Set(sections.filter { !isCollapsed($0) && ($0.parentSectionID.map {
            !store.collapsedSections.contains($0)
        } ?? true) }.flatMap { visibleAgents(in: $0).map(\.key) })
        guard !rows.contains(agent.key) else { return nil }
        var seen: Set<String> = [agent.key]
        while let holder = folded.holder(of: agent), seen.insert(holder.key).inserted {
            if rows.contains(holder.key) { return holder.ref }
            agent = holder
        }
        return nil
    }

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

    private var sections: [ListSection] {
        let sections = arrangedSections
        return held.map { ListArrangement.holding(sections, in: $0) } ?? sections
    }

    /// Every enabled host's conversations in one list (or the filtered host's).
    private var arrangedSections: [ListSection] {
        ListArrangement.sections(listSource, pinnedAt: store.pinKeys, options: listOptions,
                                 folderSource: store.folderPresentationAgents)
    }

    private var listOptions: ListOptions {
        var options = unscopedOptions
        // Search stays global, so a conversation in another project can still be found and opened.
        options.project = isSearching ? nil : scope
        return options
    }

    /// The list's options before the project scope.
    private var unscopedOptions: ListOptions {
        let hidden = store.hiddenKeys
        return ListOptions(grouping: grouping, sort: sort, filter: filter, query: query,
                           provider: providerFilter, host: hostFilter, hiddenAgents: hidden.agents, hiddenProjects: hidden.projects,
                           hostNames: hostFilter == nil ? store.hostNames : [:])
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The projects the list can be scoped to (hidden ones and other hosts' under a host filter left
    /// out), pinned first, then by latest activity.
    private var projects: [ProjectSummary] {
        ProjectScope.projects(store.allAgents + store.pinnedStandIns, pinnedAt: store.pinKeys, options: unscopedOptions)
    }

    /// The current project scope, while that project is still listed; nil for every project.
    private var scope: String? {
        projectScopeID.isEmpty ? nil : ProjectScope.resolve(projectScopeID, in: projects)
    }

    private func scopedProject(_ scope: String?, in projects: [ProjectSummary]) -> ProjectSummary? {
        scope.flatMap { id in projects.first { $0.id == id } }
    }

    private func pickScope(_ id: String?) {
        guard id != scope else { return }
        Haptics.play(.light)
        withAnimation(.snappy) { projectScopeID = id ?? "" }
    }

    private var listSource: [AgentSummary] {
        filter == .archived ? store.archivedAgents ?? [] : store.allAgents + store.pinnedStandIns
    }

    /// The filtered host, while it is still enabled.
    private var hostFilter: UUID? {
        UUID(uuidString: hostFilterID).flatMap { id in store.enabledHosts.contains { $0.id == id } ? id : nil }
    }

    /// Rows say which host they're on when more than one is shown (computed once per list body).
    private var rowBadges: [UUID: String] {
        store.showsHostBadges && hostFilter == nil ? store.hostBadges : [:]
    }

    private var moreForIsGone: Bool {
        guard let moreFor else { return false }
        return moreFor.ref.flatMap(store.agent) == nil
    }

    private var title: String {
        let base = filter == .all ? "会话" : filter.title
        if let project = scopedProject(scope, in: projects) {
            // The project's name; its host too when several are shown (as project sections say).
            let host = hostFilter == nil && store.enabledHosts.count > 1 ? project.hostID.flatMap { store.hostNames[$0] } : nil
            let name = host.map { "\(project.name) · \($0)" } ?? project.name
            return filter == .all ? name : "\(name) · \(base)"
        }
        guard let hostFilter, let name = store.hostNames[hostFilter] else { return base }
        return filter == .all ? name : "\(name) · \(base)"
    }

    /// The providers the list has conversations from, plus the one being filtered on.
    private var providers: [String] {
        var ids = Set(store.allAgents.map(\.provider))
        if let providerFilter { ids.insert(providerFilter) }
        return ids.sorted { ProviderArt.displayName(for: $0).localizedStandardCompare(ProviderArt.displayName(for: $1)) == .orderedAscending }
    }

    private func filterMark(for provider: String) -> String {
        let host = hostFilter
        let project = isSearching ? nil : scope
        let marks = Set(store.allAgents.lazy.filter {
            $0.provider == provider && (host == nil || $0.hostID == host) &&
                (project == nil || $0.scopedProjectKey == project)
        }.map { $0.providerMark(in: store) })
        return marks.count == 1 ? marks.first ?? provider : ModelReference.mark(provider: provider)
    }

    private var isFiltering: Bool { filter != .all || providerFilter != nil || hostFilter != nil }

    private func visibleAgents(in section: ListSection) -> ArraySlice<AgentSummary> {
        section.kind == .pinned && !showsAllPinned ? section.agents.prefix(Self.pinnedPreview) : section.agents[...]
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

    private func row(_ agent: AgentSummary, context: AgentRowContext, holdsSelection: Bool = false) -> some View {
        NavigationLink(value: agent.ref) {
            if compact {
                CompactAgentRow(agent: agent, context: context)
            } else {
                AgentRow(agent: agent, context: context)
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
                if agent.isUnread || store.canMarkUnread(agent) {
                    Button(agent.isUnread ? "已读" : "未读", systemImage: agent.isUnread ? "envelope.open.fill" : "envelope.badge.fill") {
                        actions.toggleRead(agent)
                    }
                    .tint(.indigo)
                }
                if store.canPin(agent), agent.workspaceId != nil {
                    let pinned = store.isPinned(agent)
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
            Button("更多", systemImage: "ellipsis.circle.fill") { moreFor = agent }
                .tint(.gray)
        }
        .contextMenu { AgentMenuItems(agent: agent) }
        // Attached to the row, so it pops from the row rather than floating mid-screen.
        .confirmationDialog(agent.displayTitle, isPresented: Binding(get: { moreFor?.key == agent.key }, set: { if !$0 { moreFor = nil } }),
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

    private func isCollapsed(_ section: ListSection) -> Bool {
        if case .folder(let group) = section.kind { return store.isFolderCollapsed(group.key) }
        return store.collapsedSections.contains(section.id)
    }

    private func header(_ section: ListSection, title: String) -> some View {
        let collapsed = store.collapsedSections.contains(section.id)
        return Button {
            store.setCollapsed(!collapsed, section: section.id)
        } label: {
            HStack(spacing: 6) {
                if section.kind == .pinned {
                    Image(systemName: "pin.fill").font(.footnote).foregroundStyle(Color.accentColor)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                if collapsed {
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

    @ViewBuilder private func emptyState(isEmpty: Bool) -> some View {
        if isEmpty {
            if filter == .archived && store.archivedAgents == nil {
                ProgressView()
            } else if !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if filter != .all {
                ContentUnavailableView("没有\(filter.title)的会话", systemImage: filter.systemImage)
            } else if let providerFilter {
                ContentUnavailableView("没有 \(ProviderArt.displayName(for: providerFilter)) 的会话", systemImage: "line.3.horizontal.decrease")
            } else if store.enabledSessions.contains(where: { $0.connection == .connected }) {
                ContentUnavailableView {
                    Label("还没有会话", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("新建一个对话，让智能体开始工作。")
                } actions: {
                    Button("新建对话") { router.newConversationInScope() }
                        .buttonStyle(.glassProminent)
                }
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

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Picker("筛选", selection: $filter) {
                    ForEach(ListOptions.Filter.allCases) { Label($0.title, systemImage: $0.systemImage).tag($0) }
                }
                .pickerStyle(.inline)
                if store.enabledHosts.count > 1 || hostFilter != nil {
                    hostPicker
                }
                // Monocode's "any agent" picker, shown once there is more than one to pick from.
                if providers.count > 1 || providerFilter != nil {
                    Picker("智能体", selection: $providerFilter) {
                        Label("全部智能体", systemImage: "person.2").tag(String?.none)
                        ForEach(providers, id: \.self) { id in
                            let identity = ModelReference.mark(provider: id)
                            let name = ProviderArt.displayName(for: id)
                            Label {
                                Text(identity == id.lowercased() ? name : "\(name) (\(id))")
                            } icon: {
                                ProviderMenuIcon.image(for: filterMark(for: id))
                            }
                            .tag(Optional(id))
                        }
                    }
                    .pickerStyle(.inline)
                }
                Section {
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
                if let project = scopedProject(scope, in: projects) {
                    router.newConversation = .init(hostID: project.hostID, projectKey: project.projectKey)
                } else {
                    router.newConversation = .init(hostID: hostFilter)
                }
            }
            .buttonStyle(.glassProminent)
        }
    }

    /// The drawer's button, leading as Monocode's menu button: its dot says another project has
    /// something waiting or unread.
    @ToolbarContentBuilder private func projectsButton(projects: [ProjectSummary], scope: String?) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showsProjects = true
            } label: {
                Image(systemName: scope == nil ? "folder" : "folder.fill")
                    .overlay(alignment: .topTrailing) {
                        if scope != nil && projects.contains(where: { $0.id != scope && $0.wantsAttention }) {
                            UnreadDot().offset(x: 4, y: -3)
                        }
                    }
            }
            .accessibilityLabel("项目")
        }
    }
}
