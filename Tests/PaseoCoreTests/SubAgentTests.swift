import Foundation
import Testing
@testable import PaseoCore

private let mini = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let laptop = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

private func agent(_ id: String, parent: String? = nil, on host: UUID = laptop, bucket: StatusBucket = .done,
                   updated: Double = 1, provider: String = "claude", title: String? = nil, workspace: String? = nil) -> AgentSummary {
    var agent = AgentSummary(
        id: id, title: title ?? id, provider: provider, model: nil, cwd: "/", projectKey: "/p", projectName: "p",
        workspaceName: nil, status: bucket == .running ? "running" : "idle", bucket: bucket, createdAt: 0, updatedAt: updated,
        lastUserMessageAt: nil, lastError: nil, archivedAt: nil, workspaceId: workspace ?? "ws-\(parent ?? id)", branch: "main", labels: [:],
        parentAgentId: parent, attentionReason: nil, modeId: nil, modes: [], thinkingOptionId: nil,
        contextUsedTokens: nil, contextMaxTokens: nil, pendingPermissions: [])
    agent.hostID = host
    return agent
}

private func rows(_ sections: [ListSection]) -> [String] { sections.flatMap { $0.agents.map(\.id) } }

// MARK: - Labels

@Test func parentLabelsFollowTheOfficialRule() {
    #expect(ParentLink.parentID(agentLabel: " p1 \n", serverLabel: nil, hostServerId: "srv") == "p1")
    #expect(ParentLink.parentID(agentLabel: "   ", serverLabel: nil, hostServerId: "srv") == nil)
    #expect(ParentLink.parentID(agentLabel: nil, serverLabel: "srv", hostServerId: "srv") == nil)
    // The server label names this daemon, or is empty: same host.
    #expect(ParentLink.parentID(agentLabel: "p1", serverLabel: "srv", hostServerId: "srv") == "p1")
    #expect(ParentLink.parentID(agentLabel: "p1", serverLabel: " ", hostServerId: "srv") == "p1")
    // Another daemon's agent is not a parent here; nor is one we can't place yet.
    #expect(ParentLink.parentID(agentLabel: "p1", serverLabel: "other", hostServerId: "srv") == nil)
    #expect(ParentLink.parentID(agentLabel: "p1", serverLabel: "srv", hostServerId: nil) == nil)
    #expect(agent("c", parent: "p1").isSubAgent && !agent("p1").isSubAgent)
}

@MainActor
@Test func cachedParentsAreResolvedAgainWhenStamped() throws {
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    let session = store.addTestSession(HostConfig(id: laptop, name: "Laptop", routes: [HostRoute(id: laptop, kind: .pairing)], serverId: "srv-laptop"))
    var untrimmed = agent("a", parent: " p ")
    untrimmed.hostID = nil
    var elsewhere = agent("b", parent: "p")
    elsewhere.parentServerId = "srv-mini"
    var here = agent("c", parent: "p")
    here.parentServerId = "srv-laptop"
    session.handle(.agents(reset: true, upserts: [untrimmed, elsewhere, here], removals: []))
    #expect(store.agent(AgentRef(hostID: laptop, agentId: "a"))?.parentAgentId == "p")
    #expect(store.agent(AgentRef(hostID: laptop, agentId: "b"))?.parentAgentId == nil)
    #expect(store.agent(AgentRef(hostID: laptop, agentId: "c"))?.parentAgentId == "p")
}

// MARK: - Folding

@Test func childrenFoldUnderAListedParentAndStayRowsOtherwise() {
    let agents = [agent("p", updated: 5), agent("c1", parent: "p", updated: 9), agent("c2", parent: "p", updated: 8),
                  agent("orphan", parent: "archived-parent", updated: 7), agent("q", updated: 1)]
    let sections = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none))
    #expect(rows(sections) == ["orphan", "p", "q"])
    // A parent on the other host with the same id holds nothing here.
    let crossHost = [agent("p", on: mini), agent("c", parent: "p", on: laptop)]
    #expect(rows(ListArrangement.sections(crossHost, pinnedAt: [:], options: ListOptions(grouping: .none))).sorted() == ["c", "p"])
    // A parent that is hidden or filtered out doesn't hold its children: they stay reachable, as
    // their workspace's row (they share the parent's), led by the newest.
    let hidden = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, hiddenAgents: [HostScope.key("p", on: laptop)]))
    #expect(rows(hidden) == ["c1", "orphan", "q"])
    #expect(ListArrangement.family(agents, options: ListOptions(hiddenAgents: [HostScope.key("p", on: laptop)])).children(of: agents[1]).map(\.id) == ["c2"])
    let other = agents + [agent("x", parent: "p", provider: "codex")]
    let codex = ListArrangement.sections(other, pinnedAt: [:], options: ListOptions(grouping: .none, provider: "codex"))
    #expect(rows(codex) == ["x"])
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
                  agent("c2", parent: "p", bucket: .running, updated: 8, title: "部署脚本")]
    let search = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, query: "部署"))
    #expect(rows(search) == ["c2", "p"])
    let waiting = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .needsInput))
    #expect(rows(waiting) == ["c1"])
    let running = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .running))
    #expect(rows(running) == ["c2"])
    // Such a row names its parent.
    let family = SubAgentFamily(agents)
    #expect(family.parent(of: agents[1])?.displayTitle == "部署")
    #expect(family.parent(of: agents[0]) == nil)
}

// MARK: - Workspaces

@Test func aWorkspaceIsOneRowLedByItsNewest() {
    let agents = [agent("d1", updated: 1, workspace: "daily"), agent("d3", updated: 3, workspace: "daily"),
                  agent("d2", bucket: .needsInput, updated: 2, workspace: "daily"), agent("solo", updated: 4)]
    let plain = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none))
    #expect(rows(plain) == ["solo", "d3"])
    let family = ListArrangement.family(agents, options: ListOptions(grouping: .none))
    let lead = agents[1]
    // The lead shows the waiting member, and lists it first.
    #expect(family.rollup(of: lead) == .init(count: 2, running: 0, needsInput: 1, isWorkspace: true))
    #expect(family.rollup(of: lead)?.text == "会话 1 待处理" && family.rollup(of: lead)?.title == "同工作区 2")
    #expect(family.children(of: lead).map(\.id) == ["d2", "d1"])
    #expect(family.holder(of: agents[0])?.id == "d3" && family.parent(of: agents[0]) == nil)
    #expect(SubAgentFamily(agents, foldsWorkspaces: true).rollup(of: agents[2]) == nil)
    // The lead carries the workspace's pin; the live member doesn't leave the pinned row for 进行中.
    let pinned = ListArrangement.sections(agents, pinnedAt: [HostScope.key("daily", on: laptop): 1], options: ListOptions(grouping: .live))
    #expect(pinned.map { "\($0.title)=\($0.agents.map(\.id))" } == ["置顶=[\"d3\"]", "已完成=[\"solo\"]"])
    // Search, filters and the archived list show members as rows of their own; so does a hidden lead's.
    #expect(rows(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, query: "d"))) == ["solo", "d3", "d2", "d1"])
    #expect(rows(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, filter: .needsInput))) == ["d2"])
    #expect(ListArrangement.family(agents, options: ListOptions(filter: .needsInput)).rollup(of: lead) == nil)
    // A provider filter is a filter too: each matching member is a row.
    #expect(rows(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, provider: "claude"))) == ["solo", "d3", "d2", "d1"])
    let hidden = ListOptions(grouping: .none, hiddenAgents: [HostScope.key("d3", on: laptop)])
    #expect(rows(ListArrangement.sections(agents, pinnedAt: [:], options: hidden)) == ["solo", "d2"])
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
    // The children are newer, but only the parent and the newer sibling can lead.
    let agents = [agent("p", updated: 2, workspace: "w"), agent("c", parent: "p", bucket: .running, updated: 9, workspace: "w"),
                  agent("s", updated: 5, workspace: "w")]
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
    #expect(SubAgentFamily.Rollup(count: 9, running: 2).compactText == "2 运行中")
    #expect(SubAgentFamily.Rollup(count: 9, running: 2, needsInput: 1).compactText == "1 待处理")
}
