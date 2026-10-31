import Foundation
import Testing
@testable import PaseoCore

private let mini = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let laptop = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

private func agent(_ id: String, parent: String? = nil, on host: UUID = laptop, bucket: StatusBucket = .done,
                   updated: Double = 1, provider: String = "claude", title: String? = nil) -> AgentSummary {
    var agent = AgentSummary(
        id: id, title: title ?? id, provider: provider, model: nil, cwd: "/", projectKey: "/p", projectName: "p",
        workspaceName: nil, status: bucket == .running ? "running" : "idle", bucket: bucket, createdAt: 0, updatedAt: updated,
        lastUserMessageAt: nil, lastError: nil, archivedAt: nil, workspaceId: "ws-\(parent ?? id)", branch: "main", labels: [:],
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
    // A parent that is hidden or filtered out doesn't hold its children: they stay reachable.
    let hidden = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, hiddenAgents: [HostScope.key("p", on: laptop)]))
    #expect(rows(hidden) == ["c1", "c2", "orphan", "q"])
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
