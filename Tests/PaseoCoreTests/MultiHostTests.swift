import Foundation
import Testing
@testable import PaseoCore

private let mini = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let laptop = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

private func agent(_ id: String, on host: UUID?, project: String = "/code/app", bucket: StatusBucket = .done,
                   updated: Double, workspace: String = "ws-1") -> AgentSummary {
    var agent = AgentSummary(
        id: id, title: id, provider: "claude", model: nil, cwd: "/", projectKey: project, projectName: "app",
        workspaceName: nil, status: bucket == .running ? "running" : "idle", bucket: bucket, createdAt: 0, updatedAt: updated,
        lastUserMessageAt: nil, lastError: nil, archivedAt: nil, workspaceId: workspace, branch: nil, labels: [:],
        parentAgentId: nil, attentionReason: nil, modeId: nil, modes: [], thinkingOptionId: nil,
        contextUsedTokens: nil, contextMaxTokens: nil, pendingPermissions: [])
    agent.hostID = host
    return agent
}

private func layout(_ sections: [ListSection]) -> [String] {
    sections.map { "\($0.title)=\($0.agents.map(\.id).joined(separator: ","))" }
}

@Test func hostsMergeIntoOneListWithoutCollidingProjectsOrPins() {
    // Both Macs have the same project path and even the same workspace id; only the laptop's is pinned.
    let agents = [
        agent("m1", on: mini, updated: 30), agent("m2", on: mini, updated: 10, workspace: "ws-3"),
        agent("b1", on: laptop, updated: 20), agent("b2", on: laptop, updated: 40, workspace: "ws-2"),
    ]
    let pins = [HostScope.key("ws-2", on: laptop): 1.0]
    let names = [mini: "Mac mini", laptop: "Laptop"]
    let sections = ListArrangement.sections(agents, pinnedAt: pins, options: ListOptions(grouping: .project, hostNames: names))
    #expect(layout(sections) == ["置顶=b2", "app · Mac mini=m1,m2", "app · Laptop=b1"])
    #expect(Set(sections.map(\.id)).count == sections.count)

    // The same workspace id on the other host is not pinned.
    let other = ListArrangement.sections(agents, pinnedAt: [HostScope.key("ws-1", on: laptop): 1], options: ListOptions(grouping: .none))
    #expect(layout(other) == ["置顶=b1", "全部=b2,m1,m2"])
}

@Test func hostFilterAndHiddenListsArePerHost() {
    let agents = [agent("x", on: mini, updated: 2), agent("x", on: laptop, updated: 1)]
    let onlyLaptop = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, host: laptop))
    #expect(onlyLaptop.flatMap(\.agents).map(\.hostID) == [laptop])
    // The same agent id on two daemons are two rows; hiding one leaves the other.
    let hidden = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, hiddenAgents: [HostScope.key("x", on: mini)]))
    #expect(hidden.flatMap(\.agents).map(\.hostID) == [laptop])
    #expect(Set(agents.map(\.key)).count == 2)
    // Hiding a project path on one host keeps the other host's project.
    let project = ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .none, hiddenProjects: [HostScope.key("/code/app", on: laptop)]))
    #expect(project.flatMap(\.agents).map(\.hostID) == [mini])
}

@Test func singleHostDataIsUnchanged() {
    let plain = agent("a", on: nil, updated: 1)
    #expect(plain.key == "a" && plain.scopedProjectKey == "/code/app" && plain.pinKey == "ws-1" && plain.ref == nil)
    let sections = ListArrangement.sections([plain], pinnedAt: [:], options: ListOptions(grouping: .project, hostNames: [mini: "Mac mini"]))
    #expect(sections.first?.title == "app")
}

@Test func hostBadgesAreShortAndDistinct() {
    #expect(HostBadges.labels(for: [(mini, "Mac mini"), (laptop, "Laptop")]) == [mini: "mini", laptop: "Laptop"])
    // Two hosts whose last words match fall back to their names.
    let c = UUID()
    let colliding = HostBadges.labels(for: [(mini, "Home Mac"), (c, "Work Mac")])
    #expect(colliding == [mini: "Home Mac", c: "Work Mac"])
    #expect(HostBadges.labels(for: [(mini, "工作电脑")])[mini] == "工作电脑")
}

@Test func heldListKeepsRowsInTheirSectionsWhileADialogIsOpen() {
    // Each in its own workspace, so none folds under another.
    let held = ListArrangement.sections([agent("a", on: mini, bucket: .running, updated: 2, workspace: "a"), agent("b", on: mini, updated: 1, workspace: "b")],
                                        pinnedAt: [:], options: ListOptions(grouping: .live))
    #expect(layout(held) == ["进行中=a", "已完成=b"])
    // a finishes (it would move to 已完成 and re-sort), b is gone, c arrives.
    let fresh = ListArrangement.sections([agent("a", on: mini, updated: 9, workspace: "a"), agent("c", on: mini, bucket: .running, updated: 5, workspace: "c")],
                                         pinnedAt: [:], options: ListOptions(grouping: .live))
    #expect(layout(fresh) == ["进行中=c", "已完成=a"])
    let still = ListArrangement.holding(fresh, in: held)
    #expect(layout(still) == ["进行中=a,c"])
    // The held row shows its latest data.
    #expect(still[0].agents[0].bucket == .done)
}

@MainActor
@Test func actionsRouteToTheConversationsOwnHost() throws {
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    let miniSession = store.addTestSession(HostConfig(id: mini, name: "Mac mini", kind: .direct))
    let laptopSession = store.addTestSession(HostConfig(id: laptop, name: "Laptop", kind: .pairing))
    // The daemons send agents without a host; each session stamps its own.
    var fromMini = agent("same-id", on: nil, updated: 1)
    var fromLaptop = agent("same-id", on: nil, updated: 2)
    fromMini.title = "on mini"
    fromLaptop.title = "on laptop"
    miniSession.handle(.agents(reset: true, upserts: [fromMini], removals: []))
    laptopSession.handle(.agents(reset: true, upserts: [fromLaptop], removals: []))

    #expect(store.allAgents.count == 2)
    let onLaptop = try #require(store.allAgents.first { $0.title == "on laptop" })
    #expect(onLaptop.hostID == laptop)
    #expect(try store.route(onLaptop) === laptopSession)
    #expect(try store.route(AgentRef(hostID: mini, agentId: "same-id")) === miniSession)
    #expect(store.agent(AgentRef(hostID: laptop, agentId: "same-id"))?.title == "on laptop")
    #expect(store.showsHostBadges)

    // Unknown host and host-less agents fail loudly instead of reaching another host.
    #expect(throws: BridgeError.self) { try store.route(AgentRef(hostID: UUID(), agentId: "same-id")) }
    #expect(throws: BridgeError.self) { try store.route(agent("x", on: nil, updated: 0)) }
    // Timeline models are per host too.
    #expect(store.timeline(for: AgentRef(hostID: mini, agentId: "same-id")) !== store.timeline(for: AgentRef(hostID: laptop, agentId: "same-id")))
}

@MainActor
@Test func legacyHostsKeepOnlyTheOneInUseConnected() throws {
    // Saved by the single-host app: no isEnabled flags, the laptop was the active host.
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let legacy = #"[{"id":"00000000-0000-0000-0000-00000000000A","name":"Mac mini","kind":"direct"},"# +
        #"{"id":"00000000-0000-0000-0000-00000000000B","name":"Laptop","kind":"pairing"}]"#
    defaults.set(Data(legacy.utf8), forKey: "paseo.hosts")
    defaults.set(laptop.uuidString, forKey: "paseo.activeHost")
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    #expect(store.enabledHosts.map(\.id) == [laptop])
    #expect(store.activeHostID == laptop)
    // Migrated once: the flags are on disk now, so a second launch keeps the user's later choices.
    #expect(HostStore(defaults: defaults).hosts.allSatisfy { !$0.isLegacy })
}

@MainActor
@Test func theDefaultHostIsAlwaysAnEnabledOne() throws {
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let saved = [HostConfig(id: mini, name: "Mac mini", kind: .direct, isEnabled: false),
                 HostConfig(id: laptop, name: "Laptop", kind: .pairing, isEnabled: true)]
    defaults.set(try JSONEncoder().encode(saved), forKey: "paseo.hosts")
    defaults.set(mini.uuidString, forKey: "paseo.activeHost")
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    // The stored default was turned off, so the enabled host takes over.
    #expect(store.activeHostID == laptop)
}
