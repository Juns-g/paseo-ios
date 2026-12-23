import Foundation
import Testing
@testable import PaseoCore

private let mini = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let laptop = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

private func agent(_ id: String, parent: String? = nil, on host: UUID = laptop, bucket: StatusBucket = .done,
                   created: Double = 0, updated: Double = 1, provider: String = "claude",
                   title: String? = nil, workspace: String? = nil) -> AgentSummary {
    var agent = AgentSummary(
        id: id, title: title ?? id, provider: provider, model: nil, cwd: "/", projectKey: "/p", projectName: "p",
        workspaceName: nil, status: bucket == .running ? "running" : "idle", bucket: bucket, createdAt: created, updatedAt: updated,
        lastUserMessageAt: nil, lastError: nil, archivedAt: nil, workspaceId: workspace ?? "ws-\(parent ?? id)", branch: "main", labels: [:],
        parentAgentId: parent, attentionReason: nil, modeId: nil, modes: [], thinkingOptionId: nil,
        contextUsedTokens: nil, contextMaxTokens: nil, pendingPermissions: [])
    agent.hostID = host
    return agent
}

private func rows(_ sections: [ListSection]) -> [String] { sections.flatMap { $0.agents.map(\.id) } }

// MARK: - Labels

@Test func parentsResolveUsingExactHostQualifiedIdentities() {
    let local = agent("p")
    let foreign = agent("p", on: mini)
    var child = agent("child", parent: "p")
    let servers = [mini: "mini-server", laptop: "laptop-server"]
    let directory = [local, foreign]
    let unqualified = ListArrangement.family(directory + [child], options: .init(), serverIDs: servers)
    #expect(unqualified.parent(of: child)?.ref == local.ref)
    child.parentServerId = "mini-server"
    let remote = ListArrangement.family(directory + [child], options: .init(), serverIDs: servers)
    #expect(remote.parent(of: child)?.ref == foreign.ref)
    for hidden in [ListOptions(hiddenAgents: [foreign.key]), ListOptions(hiddenProjects: [foreign.scopedProjectKey])] {
        let family = ListArrangement.family(directory + [child], options: hidden, serverIDs: servers)
        #expect(family.parent(of: child) == nil)
        #expect(family.memberHint(of: child) == "子任务")
    }
    #expect(SubAgentFamily([local, child], serverIDs: servers).parent(of: child) == nil)
    #expect(SubAgentFamily(directory + [child]).parent(of: child) == nil)
    let aliases = SubAgentFamily(directory + [child], serverIDs: [laptop: "mini-server", mini: "mini-server"])
    #expect(aliases.parent(of: child)?.ref == local.ref)
    #expect(!agent("blank", parent: " ").isSubAgent)
}

@Test @MainActor func cachedParentsSurviveDecodingAndHostStamping() throws {
    let suite = "parent-identities-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    let hostID = UUID()
    let session = store.addTestSession(HostConfig(id: hostID, name: "Laptop", routes: [], serverId: "srv-laptop"))
    defer {
        session.stop(persisting: false)
        defaults.removePersistentDomain(forName: suite)
    }
    var elsewhere = agent("b", parent: " p ")
    elsewhere.parentServerId = "srv-mini"
    let decoded = try JSONDecoder().decode(AgentSummary.self, from: JSONEncoder().encode(elsewhere))
    session.handle(.agents(reset: true, upserts: [decoded], removals: []))
    let stamped = try #require(store.agent(AgentRef(hostID: hostID, agentId: "b")))
    #expect(stamped.parentAgentId == " p " && stamped.parentServerId == "srv-mini")
}

// MARK: - Folding

@Test func childrenFoldUnderAListedParentOrGoToTheBottomSection() {
    let agents = [agent("p", updated: 5), agent("c1", parent: "p", updated: 9), agent("c2", parent: "p", updated: 8),
                  agent("orphan", parent: "archived-parent", updated: 7), agent("q", updated: 1)]
    let sections = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none))
    #expect(rows(sections) == ["p", "q", "orphan"])
    #expect(sections.last?.kind == .externalChildren && sections.last?.title == "外部子任务")
    // A parent on the other host with the same id holds nothing here.
    let crossHost = [agent("p", on: mini), agent("c", parent: "p", on: laptop)]
    #expect(rows(ListArrangement.sections(crossHost, pinnedAt: [:], options: ListOptions(grouping: .none))).sorted() == ["c", "p"])
    let hidden = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, hiddenAgents: [HostScope.key("p", on: laptop)]))
    #expect(rows(hidden) == ["q", "c1", "c2", "orphan"])
    let other = agents + [agent("x", parent: "p", provider: "codex")]
    let codex = ListArrangement.sections(other, pinnedAt: [:], options: ListOptions(grouping: .none, provider: "codex"))
    #expect(rows(codex) == ["x"] && codex.first?.kind == .externalChildren)
    let plan = ListArrangement.renderPlan(codex, collapsed: [], collapsedFolders: [:], pinnedLimit: nil)
    #expect(plan.first?.header == .row && plan.first?.isCollapsed == true && plan.first?.agents.isEmpty == true)
}

@Test func sectionsAndPinnedCountTopLevelRowsOnly() {
    let agents = [agent("p", bucket: .running, updated: 5)] + (1...13).map { agent("c\($0)", parent: "p", bucket: .running, updated: Double($0)) }
        + [agent("d", updated: 2)]
    let live = ListArrangement.sections(agents, pinnedAt: [HostScope.key("ws-p", on: laptop): 1], options: ListOptions(grouping: .live))
    // The children share the parent's workspace, so they'd be pinned with it; folded, only the parent is.
    #expect(live.map { "\($0.title)=\($0.agents.count)" } == ["置顶=1", "已完成=1"])
}

@Test func searchAndFiltersShowMatchingChildrenAsRows() {
    let agents = [agent("p", updated: 5, title: "部署"), agent("c1", parent: "p", bucket: .needsInput, updated: 9, title: "检查日志"),
                  agent("c2", parent: "p", bucket: .running, updated: 8, title: "部署脚本"),
                  agent("c3", parent: "p", bucket: .attention, updated: 7, title: "读取报告")]
    let search = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, query: "部署"))
    #expect(rows(search) == ["c2", "p"])
    let waiting = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .needsInput))
    #expect(rows(waiting) == ["c1"])
    let running = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .running))
    #expect(rows(running) == ["c2"])
    let unread = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .unread))
    #expect(rows(unread) == ["c3"])
    // Such a row names its parent.
    let family = SubAgentFamily(agents)
    #expect(family.parent(of: agents[1])?.displayTitle == "部署")
    #expect(family.parent(of: agents[0]) == nil)
}

// MARK: - Workspaces

@Test func aWorkspaceKeepsItsOldestKnownLeadAndMembersKeepTheirOwnTitles() {
    var older = agent("d1", created: 10, updated: 1, workspace: "daily")
    older.workspaceName = "Shared name"
    older.model = "lead-model"
    var younger = agent("d3", created: 20, updated: 9, provider: "codex", workspace: "daily")
    younger.workspaceName = older.workspaceName
    var unknown = agent("d2", bucket: .needsInput, updated: 2, workspace: "daily")
    unknown.title = nil
    unknown.workspaceName = older.workspaceName
    let agents = [younger, unknown, older, agent("solo", updated: 4)]
    let plain = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none))
    #expect(rows(plain) == ["d1", "solo"])
    #expect(plain.first?.agents.first == older)
    let family = ListArrangement.family(agents, options: ListOptions(grouping: .none))
    #expect(family.rollup(of: older) == .init(count: 2, running: 0, needsInput: 1, isWorkspace: true))
    #expect(family.children(of: older).map(\.id) == ["d2", "d3"])
    #expect(family.title(of: older) == "Shared name")
    #expect(family.title(of: younger) == "d3" && family.title(of: unknown) == "未命名会话")
    #expect(family.holder(of: younger)?.id == "d1" && family.parent(of: younger) == nil)
    #expect(family.updatedAt(of: older) == 9)
    let promoted = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions())
    #expect(promoted.first?.kind == .live && promoted.first?.agents.first?.bucket == .done)
    let pinned = ListArrangement.sections(agents, pinnedAt: [HostScope.key("daily", on: laptop): 1], options: ListOptions(grouping: .live))
    #expect(pinned.map(\.kind) == [.pinned, .finished] && rows(pinned) == ["d1", "solo"])
    #expect(rows(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, query: "Shared name"))) == ["d1"])
    #expect(rows(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .needsInput))) == ["d2"])
    let byProvider = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, provider: "codex"))
    #expect(byProvider.map(\.kind) == [.externalChildren] && rows(byProvider) == ["d3"])
    #expect(family.memberHint(of: younger) == "↳ Shared name")
    let hidden = ListOptions(grouping: .none, hiddenAgents: [older.key])
    #expect(rows(ListArrangement.sections(agents, pinnedAt: [:], options: hidden)) == ["d3", "solo"])
}

@Test func workspacesFoldOnlyWithAnIdAndOnOneHost() {
    var loose = agent("a", updated: 2)
    loose.workspaceId = nil
    var other = agent("b", updated: 1)
    other.workspaceId = nil
    let crossHost = [agent("m", on: mini, updated: 3, workspace: "w"), agent("l", on: laptop, updated: 4, workspace: "w")]
    #expect(rows(ListArrangement.sections([loose, other] + crossHost, pinnedAt: [:], options: ListOptions(grouping: .none))) == ["l", "m", "a", "b"])
}

@Test func aParentOutranksItsChildrenAndBringsThemAlong() {
    let agents = [agent("p", created: 3, updated: 2, workspace: "w"),
                  agent("c", parent: "p", bucket: .running, created: 1, updated: 9, workspace: "w"),
                  agent("s", created: 2, updated: 5, workspace: "w")]
    #expect(rows(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none))) == ["s"])
    let family = ListArrangement.family(agents, options: ListOptions())
    // The folded parent's running child still shows on the lead, and in its list.
    #expect(family.rollup(of: agents[2]) == .init(count: 2, running: 1, needsInput: 0, isWorkspace: true))
    #expect(family.children(of: agents[2]).map(\.id) == ["c", "p"])
    #expect(family.rollup(of: agents[0])?.text == "子任务 1 运行中")
    // Alone with its children, a parent leads its workspace and still says 子任务.
    let alone = Array(agents.prefix(2))
    #expect(rows(ListArrangement.sections(alone, pinnedAt: [:], options: ListOptions(grouping: .none))) == ["p"])
    #expect(ListArrangement.family(alone, options: ListOptions()).rollup(of: agents[0])?.title == "子任务 1")
}

@Test func explicitOrphansAndCyclesDoNotFallBackToTheWorkspaceLead() {
    var archived = agent("archived", created: 1, workspace: "w")
    archived.archivedAt = 10
    let lead = agent("lead", created: 2, workspace: "w")
    let tied = agent("tied", created: 2, updated: 100, workspace: "w")
    let orphan = agent("orphan", parent: "archived", created: 1, workspace: "w")
    let grandchild = agent("grandchild", parent: "orphan", workspace: "w")
    let cycle = [agent("a", parent: "b", workspace: "w"), agent("b", parent: "a", workspace: "w")]
    let agents = [archived, lead, tied, orphan, grandchild] + cycle
    let family = ListArrangement.family(agents, options: .init())
    #expect(family.children(of: lead).map(\.key) == [tied.key])
    #expect(family.children(of: orphan).map(\.key) == [grandchild.key])
    #expect(family.parent(of: orphan) == nil)
    #expect(cycle.allSatisfy { family.parent(of: $0) == nil && family.holder(of: $0) == nil })
    let sections = ListArrangement.sections(agents.filter { !$0.isArchived }, pinnedAt: [:], options: .init(grouping: .none))
    #expect(sections.last?.kind == .externalChildren && Set(sections.last?.agents.map(\.id) ?? []) == ["orphan", "a", "b"])
}

// MARK: - Roll-up and the children list

@Test func parentsSayHowManyChildrenWorkOrWait() {
    var agents = [agent("p", updated: 1), agent("idle", parent: "p", updated: 3), agent("busy", parent: "p", bucket: .running, updated: 2)]
    var family = SubAgentFamily(agents)
    #expect(family.rollup(of: agents[0]) == .init(count: 2, running: 1, needsInput: 0))
    #expect(family.rollup(of: agents[0])?.text == "子任务 1 运行中")
    #expect(family.rollup(of: agents[1]) == nil)
    // Running first, then the newest.
    #expect(family.children(of: agents[0]).map(\.id) == ["busy", "idle"])

    agents.append(agent("asks", parent: "p", bucket: .needsInput, updated: 0))
    family = SubAgentFamily(agents)
    #expect(family.rollup(of: agents[0])?.text == "子任务 1 待处理")
    agents = [agent("p"), agent("a", parent: "p"), agent("b", parent: "p")]
    #expect(SubAgentFamily(agents).rollup(of: agents[0])?.text == "2 个子任务")

    // Archived children don't count; an agent can't be its own parent.
    var archived = agent("old", parent: "p")
    archived.archivedAt = 1
    let selfish = agent("s", parent: "s")
    family = SubAgentFamily(agents + [archived, selfish])
    #expect(family.rollup(of: agents[0])?.count == 2)
    #expect(family.rollup(of: selfish) == nil && family.parent(of: selfish) == nil)
    #expect(rows(ListArrangement.sections([selfish], pinnedAt: [:], options: ListOptions(grouping: .none))) == ["s"])
}

@Test func rowsShowTheShortCount() {
    #expect(SubAgentFamily.Rollup(count: 9).compactText == "9")
    #expect(SubAgentFamily.Rollup(count: 9, running: 2).compactText == "9 · 2 运行中")
    #expect(SubAgentFamily.Rollup(count: 9, running: 2, needsInput: 1).compactText == "9 · 1 待处理")
}
