import Foundation

package struct ListProjectChip: Equatable, Identifiable {
    package enum Attention: Equatable { case none, running, unread, needsInput }

    package let id: String
    package let projectKey: String
    package let name: String
    package let isSelected: Bool
    package let attention: Attention

    init(id: String, projectKey: String, name: String, isSelected: Bool, attention: Attention = .none) {
        self.id = id
        self.projectKey = projectKey
        self.name = name
        self.isSelected = isSelected
        self.attention = attention
    }

    init(_ project: ProjectSummary, scope: String?) {
        let attention: Attention = if project.needsInput > 0 { .needsInput }
        else if project.unread > 0 { .unread }
        else if project.running > 0 { .running }
        else { .none }
        self.init(id: project.id, projectKey: project.projectKey, name: project.name,
                  isSelected: project.id == scope, attention: attention)
    }
}

package struct ListRowDetails {
    package let providerMark: String
    package let hostBadge: String?
    package let subAgents: SubAgentFamily.Rollup?
    package let title: String
    package let memberHint: String?
    package let activityAt: Double
    package let isPinned: Bool
    package let canPin: Bool
    package let canMarkUnread: Bool
}

package final class ConversationListSnapshot {
    package let projects: [ProjectSummary]
    package let projectTotal: Int
    package let chips: [ListProjectChip]
    package let hasOtherProjectAttention: Bool
    package let scopedProject: ProjectSummary?
    package let hostNames: [UUID: String]
    package let hostFilter: UUID?
    package let titlePrefix: String?
    package let archiveLoaded: Bool
    package let isSearching: Bool
    package let providers: [String]
    package let providerMarks: [String: String]
    package let sections: [ListSection]
    package let rowDetails: [String: ListRowDetails]
    fileprivate let family: SubAgentFamily
    fileprivate let byKey: [String: AgentSummary]

    package var scope: String? { scopedProject?.id }

    @MainActor fileprivate init(directory: ListDirectory, projects: [ProjectSummary], options: ListOptions,
                     projectSelection: String) {
        self.projects = projects
        projectTotal = projects.reduce(0) { $0 + $1.count }
        let scopedProject = projects.first { $0.id == projectSelection }
        self.scopedProject = scopedProject
        let scope = scopedProject?.id
        chips = [ListProjectChip(id: "", projectKey: "", name: "全部", isSelected: scope == nil)]
            + projects.map { ListProjectChip($0, scope: scope) }
        hasOtherProjectAttention = scope != nil && projects.contains { $0.id != scope && $0.wantsAttention }
        hostFilter = options.host
        let hostNames = options.host == nil ? directory.hostNames : [:]
        self.hostNames = hostNames
        if let scopedProject {
            let hostName = hostNames.count > 1 ? scopedProject.hostID.flatMap { hostNames[$0] } : nil
            titlePrefix = hostName.map { "\(scopedProject.name) · \($0)" } ?? scopedProject.name
        } else {
            titlePrefix = options.host.flatMap { directory.hostNames[$0] }
        }

        archiveLoaded = directory.archived != nil
        byKey = directory.byKey
        isSearching = !options.query.isEmpty
        var options = options
        options.project = isSearching ? nil : scope
        options.hostNames = hostNames
        options.hiddenAgents = directory.hiddenAgents
        options.hiddenProjects = directory.hiddenProjects
        let source = options.filter == .archived ? directory.archived ?? [] : directory.liveAndStandIns
        let family = directory.family
        self.family = family
        sections = ListArrangement.arrange(source, pinnedAt: directory.pins, options: options,
                                           folders: directory.folders, family: family)
        let folding = ListArrangement.folds(options)
        rowDetails = Dictionary(sections.flatMap { section in
            section.agents.map { agent in
                (agent.key, directory.rowDetails(agent, folding: folding, showHost: options.host == nil))
            }
        }, uniquingKeysWith: { first, _ in first })

        var providers = directory.providers
        if let provider = options.provider { providers.insert(provider) }
        self.providers = providers.sorted {
            ModelReference.providerDisplayName($0).localizedStandardCompare(ModelReference.providerDisplayName($1)) == .orderedAscending
        }
        let markScope: ListDirectory.MarkScope = options.project.map { .project($0) } ??
            options.host.map { .host($0) } ?? .all
        providerMarks = directory.providerMarks[markScope] ?? [:]
    }

    package func contains(_ ref: AgentRef) -> Bool { byKey[HostScope.key(ref.agentId, on: ref.hostID)] != nil }

    /// A hidden/collapsed row never represents the sidebar's selection. A folded conversation can
    /// highlight its nearest visible holder, including a holder in the pinned preview.
    package func selectionHolder(for ref: AgentRef?, in plan: ConversationListPlan) -> AgentRef? {
        guard let ref, var agent = byKey[HostScope.key(ref.agentId, on: ref.hostID)],
              !plan.visibleKeys.contains(agent.key) else { return nil }
        var visited: Set<String> = [agent.key]
        while let holder = family.holder(of: agent), visited.insert(holder.key).inserted {
            if plan.visibleKeys.contains(holder.key) { return holder.ref }
            agent = holder
        }
        return nil
    }
}

package final class ConversationListPlan {
    package let sections: [ListRenderSection]
    fileprivate let visibleKeys: Set<String>

    fileprivate init(_ sections: [ListRenderSection]) {
        self.sections = sections
        visibleKeys = Set(sections.flatMap { $0.agents.map(\.key) })
    }
}

/// Shared by the list and details. The directory is keyed by host inventory and server identity.
/// Source getters run even on hits so SwiftUI observes inventory and identity changes.
@MainActor package final class ConversationListCache {
    private var sources: [ListHostSource.Key] = []
    private var directory: ListDirectory?
    private var catalog: (host: UUID?, projects: [ProjectSummary])?
    private var projection: (options: ListOptions, project: String, snapshot: ConversationListSnapshot)?
    private var rendering: (key: PlanKey, plan: ConversationListPlan)?

    private struct PlanKey: Equatable {
        let snapshot: ObjectIdentifier
        let held: ObjectIdentifier?
        let collapsed: Set<String>
        let folders: [UUID: Set<String>]
        let pinnedLimit: Int?
        let showsExternalChildren: Bool
    }

    package init() {}

    private func currentDirectory(_ store: AppStore) -> ListDirectory {
        let sessions = store.sessions
        let input = store.enabledHosts.map { ListHostSource(host: $0, session: sessions[$0.id]) }
        let keys = input.map(\.key)
        if directory == nil || sources != keys {
            sources = keys
            directory = ListDirectory(input)
            catalog = nil
            projection = nil
            rendering = nil
        }
        return directory!
    }

    func family(store: AppStore) -> SubAgentFamily { currentDirectory(store).family }

    package func snapshot(store: AppStore, options: ListOptions, projectSelection: String) -> ConversationListSnapshot {
        let directory = currentDirectory(store)
        var options = options
        options.query = options.query.trimmingCharacters(in: .whitespaces)
        if let host = options.host, directory.hostNames[host] == nil { options.host = nil }
        if let projection, projection.options == options, projection.project == projectSelection {
            return projection.snapshot
        }
        if catalog == nil || catalog?.host != options.host {
            let projects = ProjectScope.projects(directory.liveAndStandIns, pinnedAt: directory.pins,
                                                 options: .init(host: options.host, hiddenAgents: directory.hiddenAgents,
                                                                hiddenProjects: directory.hiddenProjects),
                                                 family: directory.family)
            catalog = (options.host, projects)
        }
        let snapshot = ConversationListSnapshot(directory: directory, projects: catalog!.projects,
                                                options: options, projectSelection: projectSelection)
        projection = (options, projectSelection, snapshot)
        rendering = nil
        return snapshot
    }

    package func plan(for snapshot: ConversationListSnapshot, holding held: ConversationListSnapshot?,
                      collapsed: Set<String>, collapsedFolders: [UUID: Set<String>],
                      pinnedLimit: Int?, showsExternalChildren: Bool = false) -> ConversationListPlan {
        let key = PlanKey(snapshot: ObjectIdentifier(snapshot), held: held.map(ObjectIdentifier.init),
                          collapsed: collapsed, folders: collapsedFolders, pinnedLimit: pinnedLimit,
                          showsExternalChildren: showsExternalChildren)
        if let rendering, rendering.key == key { return rendering.plan }
        let sections = held.map { ListArrangement.holding(snapshot.sections, in: $0.sections) } ?? snapshot.sections
        let plan = ConversationListPlan(ListArrangement.renderPlan(sections, collapsed: collapsed,
                                                                  collapsedFolders: collapsedFolders, pinnedLimit: pinnedLimit,
                                                                  showsExternalChildren: showsExternalChildren))
        rendering = (key, plan)
        return plan
    }
}

@MainActor private struct ListHostSource {
    struct Key: Equatable {
        let id: UUID
        let name: String
        let session: UUID?
        let revision: Int?
        let serverID: String?
        let canPin: Bool
        let canMarkUnread: Bool
    }

    let key: Key
    let live: [String: AgentSummary]
    let archived: [AgentSummary]?
    let pinnedArchived: [String: AgentSummary]
    let details: [String: AgentSummary]
    let pins: [String: Double]
    let providerBases: [String: String]
    let hidden: HostSession.ListHidden?

    init(host: HostConfig, session: HostSession?) {
        live = session?.agents ?? [:]
        archived = session?.archived
        pinnedArchived = session?.pinnedArchived ?? [:]
        details = session?.agentDetails ?? [:]
        pins = session?.pinnedAt ?? [:]
        providerBases = session?.providerBases ?? [:]
        hidden = session?.hiddenForList
        let server = session?.server
        key = Key(id: host.id, name: host.name, session: session?.listIdentity, revision: session?.listRevision,
                  serverID: server?.serverId ?? session?.host.serverId ?? host.serverId,
                  canPin: server?.canPin == true, canMarkUnread: server?.canMarkUnread == true)
    }
}

@MainActor fileprivate struct ListDirectory {
    enum MarkScope: Hashable {
        case all, host(UUID), project(String)
    }

    private struct ProviderModel: Hashable {
        let provider: String
        let model: String?

        init(_ agent: AgentSummary) {
            provider = agent.provider
            model = agent.model
        }
    }

    var hostNames: [UUID: String] = [:]
    var hiddenAgents: Set<String> = []
    var hiddenProjects: Set<String> = []
    var liveAndStandIns: [AgentSummary] = []
    var archived: [AgentSummary]?
    var byKey: [String: AgentSummary] = [:]
    var pins: [String: Double] = [:]
    var folders: [AgentFolderKey: AgentFolderGroup] = [:]
    var providers: Set<String> = []
    var providerMarks: [MarkScope: [String: String]] = [:]
    private(set) var family = SubAgentFamily([AgentSummary]())
    private var workspaceCounts: [String: Int] = [:]
    private var hostBadges: [UUID: String] = [:]
    private var marks: [UUID: [ProviderModel: String]] = [:]
    private var pinHosts: Set<UUID> = []
    private var markUnreadHosts: Set<UUID> = []

    init(_ sources: [ListHostSource]) {
        var folderSource: [AgentSummary] = []
        hostNames = Dictionary(uniqueKeysWithValues: sources.map { ($0.key.id, $0.key.name) })
        if sources.lazy.filter({ $0.key.session != nil }).count > 1 {
            hostBadges = HostBadges.labels(for: sources.map { ($0.key.id, $0.key.name) })
        }
        for source in sources {
            let host = source.key.id
            if source.key.canPin { pinHosts.insert(host) }
            if source.key.canMarkUnread { markUnreadHosts.insert(host) }
            if let hidden = source.hidden {
                hiddenAgents.formUnion(hidden.agents.map { HostScope.key($0, on: host) })
                hiddenProjects.formUnion(hidden.projects.map { HostScope.key($0, on: host) })
            }
            for (workspace, at) in source.pins { pins[HostScope.key(workspace, on: host)] = at }

            var hostMarks: [ProviderModel: String] = [:]
            var ids: Set<String> = []
            var folderIDs: Set<String> = []
            func index(_ agent: AgentSummary, forFolder: Bool = true) -> String {
                if ids.insert(agent.id).inserted { byKey[agent.key] = agent }
                if forFolder, folderIDs.insert(agent.id).inserted, agent.folderKey != nil { folderSource.append(agent) }
                let key = ProviderModel(agent)
                if let mark = hostMarks[key] { return mark }
                let mark = ModelReference.mark(provider: agent.provider, baseProvider: source.providerBases[agent.provider],
                                               model: agent.model)
                hostMarks[key] = mark
                return mark
            }

            var listedWorkspaces: Set<String> = []
            for agent in source.live.values {
                liveAndStandIns.append(agent)
                if let workspace = agent.workspaceId, let pinKey = agent.pinKey {
                    listedWorkspaces.insert(workspace)
                    workspaceCounts[pinKey, default: 0] += 1
                }
                let mark = index(agent)
                providers.insert(agent.provider)
                record(mark, provider: agent.provider, scope: .all)
                record(mark, provider: agent.provider, scope: .host(host))
                record(mark, provider: agent.provider, scope: .project(agent.scopedProjectKey))
            }
            if let loaded = source.archived {
                if archived == nil { archived = [] }
                archived?.append(contentsOf: loaded)
                for agent in loaded { _ = index(agent) }
            }
            for agent in source.pinnedArchived.values {
                let isPinned = agent.workspaceId.flatMap { source.pins[$0] } != nil
                _ = index(agent, forFolder: isPinned)
                if isPinned, !listedWorkspaces.contains(agent.workspaceId ?? "") { liveAndStandIns.append(agent) }
            }
            for agent in source.details.values { _ = index(agent) }
            marks[host] = hostMarks
        }
        folders = AgentFolderGroup.resolve(folderSource)
        let serverIDs = Dictionary(uniqueKeysWithValues: sources.compactMap { source in
            source.key.serverID.map { (source.key.id, $0) }
        })
        family = ListArrangement.family(liveAndStandIns + (archived ?? []),
                                        options: .init(hiddenAgents: hiddenAgents, hiddenProjects: hiddenProjects),
                                        serverIDs: serverIDs)
    }

    private mutating func record(_ mark: String, provider: String, scope: MarkScope) {
        let existing = providerMarks[scope]?[provider]
        if existing == nil { providerMarks[scope, default: [:]][provider] = mark }
        else if existing != mark { providerMarks[scope]?[provider] = ModelReference.mark(provider: provider) }
    }

    func rowDetails(_ agent: AgentSummary, folding: Bool, showHost: Bool) -> ListRowDetails {
        let host = agent.hostID
        let mark = host.flatMap { marks[$0]?[ProviderModel(agent)] }
            ?? ModelReference.mark(provider: agent.provider, model: agent.model)
        return ListRowDetails(providerMark: mark, hostBadge: showHost ? host.flatMap { hostBadges[$0] } : nil,
                              subAgents: family.rollup(of: agent), title: family.title(of: agent),
                              memberHint: family.memberHint(of: agent),
                              activityAt: folding ? family.updatedAt(of: agent) : agent.updatedAt,
                              isPinned: agent.pinKey.flatMap { pins[$0] } != nil,
                              canPin: host.map { pinHosts.contains($0) } == true && agent.workspaceId != nil,
                              canMarkUnread: host.map { markUnreadHosts.contains($0) } == true &&
                                agent.bucket == .done && !agent.isArchived &&
                                agent.pinKey.map { workspaceCounts[$0, default: 0] <= 1 } == true)
    }
}
