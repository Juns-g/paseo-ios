import Foundation
import Testing
@testable import PaseoCore

private let mac = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let mini = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

private func agent(_ id: String, project: String = "p1", host: UUID = mac, bucket: StatusBucket = .done, updated: Double,
                   workspace: String? = nil, parent: String? = nil) -> AgentSummary {
    var summary = AgentSummary(
        id: id, title: id, provider: "claude", model: nil, cwd: "/", projectKey: project, projectName: project.uppercased(),
        workspaceName: nil, status: bucket == .running ? "running" : "idle", bucket: bucket, createdAt: 0, updatedAt: updated,
        lastUserMessageAt: nil, lastError: nil, archivedAt: nil, workspaceId: workspace ?? "w-\(id)", branch: nil, labels: [:],
        parentAgentId: parent, attentionReason: bucket == .attention ? "finished" : nil, modeId: nil, modes: [], thinkingOptionId: nil,
        contextUsedTokens: nil, contextMaxTokens: nil, pendingPermissions: [])
    summary.hostID = host
    return summary
}

private func ids(_ sections: [ListSection]) -> [String] {
    sections.map { "\($0.id)=\($0.agents.map(\.id).joined(separator: ","))" }
}

@Test func newConversationUsesNewestMatchingActiveAliasOnTheSelectedHost() {
    let first = ProjectInfo(id: "old", key: "p1", name: "Atlas", path: "/Users/fixture/old/Atlas", kind: "git")
    let second = ProjectInfo(id: "current", key: "p1", name: "Atlas", path: "/Users/fixture/current/Atlas/", kind: "git")
    let other = ProjectInfo(id: "other", key: "p2", name: "Demo", path: "/demo", kind: "git")
    let projects = [first, second, other]
    var recent = agent("recent", updated: 10)
    recent.cwd = "/Users/fixture/current/Atlas///"
    var unmatched = agent("worktree", updated: 20)
    unmatched.cwd = "/Users/fixture/current/./Atlas"
    var archived = agent("archived", updated: 30)
    archived.cwd = first.path
    archived.archivedAt = 31
    var remote = agent("remote", host: mini, updated: 40)
    remote.cwd = first.path
    let agents = [recent, unmatched, archived, remote]
    for key in ["p1", "missing", nil] {
        #expect(ProjectInfo.defaultSelection(in: projects, agents: agents, on: mac, projectKey: key) == second)
    }
    #expect(ProjectInfo.defaultSelection(in: projects, agents: agents, on: mini, projectKey: "p1") == first)
    #expect(ProjectInfo.defaultSelection(in: projects, agents: [unmatched], on: mac, projectKey: "p1") == first)
    #expect(ProjectInfo.defaultSelection(in: projects, agents: [archived], on: mac, projectKey: nil) == first)
    #expect(ProjectInfo.defaultSelection(in: projects, agents: agents, on: mac, projectKey: "p2") == other)
    #expect(ProjectInfo.defaultSelection(in: [], agents: agents, on: mac, projectKey: nil) == nil)
    #expect(ProjectInfo.menuTitles(for: projects) == ["old": "Atlas · ~/old/Atlas", "current": "Atlas · ~/current/Atlas/", "other": "Demo"])
}

@Test func newConversationPreservesRootAndLegacyProjectNameFallback() {
    let first = ProjectInfo(id: "other", key: nil, name: "Other", path: "/other", kind: "directory")
    let root = ProjectInfo(id: "root", key: nil, name: "P1", path: "/", kind: "directory")
    let sibling = ProjectInfo(id: "sibling", key: nil, name: "P1", path: "/other/P1", kind: "directory")
    var recent = agent("recent", updated: 10)
    recent.cwd = "///"
    #expect(ProjectInfo.defaultSelection(in: [first, sibling, root], agents: [recent], on: mac, projectKey: nil) == root)
}

@Test func aProjectScopeKeepsOnlyThatProjectAcrossEverySection() {
    let agents = [
        agent("a", project: "p1", bucket: .running, updated: 50), agent("b", project: "p2", bucket: .running, updated: 40),
        agent("c", project: "p1", updated: 30), agent("d", project: "p2", updated: 20), agent("e", project: "p1", updated: 10),
        // The same path on another host is another project.
        agent("f", project: "p1", host: mini, updated: 60),
    ]
    let p1 = HostScope.key("p1", on: mac)
    let pins = [HostScope.key("w-e", on: mac): 1.0, HostScope.key("w-d", on: mac): 2.0]
    let scoped = ListArrangement.sections(agents, pinnedAt: pins, options: ListOptions(project: p1))
    #expect(ids(scoped) == ["pinned=e", "live=a", "finished=c"])
    // Everything (no scope) is unchanged.
    let all = ListArrangement.sections(agents, pinnedAt: pins, options: ListOptions())
    #expect(ids(all) == ["pinned=d,e", "live=a,b", "finished=f,c"])
    // Filters and grouping still work inside the scope.
    #expect(ids(ListArrangement.sections(agents, pinnedAt: [:], options: ListOptions(grouping: .project, filter: .running, project: p1)))
        == ["project:\(p1)=a"])
}

@Test func projectsComePinnedFirstThenByLatestActivityWithTheirCounts() {
    let agents = [
        agent("a", project: "old", updated: 10),
        agent("b", project: "new", bucket: .running, updated: 90), agent("c", project: "new", bucket: .needsInput, updated: 30),
        agent("d", project: "new", bucket: .attention, updated: 20),
        // A sub-agent folds under its parent, so it isn't counted as a row.
        agent("e", project: "new", updated: 80, parent: "b"),
        agent("f", project: "pinned", updated: 5),
        agent("g", project: "mid", updated: 50),
    ]
    let projects = ProjectScope.projects(agents, pinnedAt: [HostScope.key("w-f", on: mac): 1], options: ListOptions())
    #expect(projects.map(\.projectKey) == ["pinned", "new", "mid", "old"])
    let new = projects[1]
    #expect(new.id == HostScope.key("new", on: mac))
    #expect(new.name == "NEW")
    #expect((new.count, new.running, new.needsInput, new.unread) == (3, 1, 1, 1))
    #expect(new.latest == 90)
    #expect(new.wantsAttention)
    #expect(projects[0].isPinned && !projects[2].isPinned)
}

@Test func projectsRespectHiddenItemsAndTheHostFilterButNotTheStatusFilter() {
    let agents = [
        agent("a", project: "p1", updated: 10), agent("b", project: "p2", updated: 20),
        agent("c", project: "p3", host: mini, updated: 30), agent("d", project: "p4", updated: 40),
    ]
    let options = ListOptions(filter: .running, query: "zzz", host: mac, hiddenAgents: [HostScope.key("d", on: mac)],
                              hiddenProjects: [HostScope.key("p2", on: mac)], project: HostScope.key("p1", on: mac))
    #expect(ProjectScope.projects(agents, pinnedAt: [:], options: options).map(\.projectKey) == ["p1"])
}

@Test func steppingGoesThroughAllThenEachProjectAndStopsAtTheEnds() {
    let projects = ProjectScope.projects([agent("a", project: "p1", updated: 20), agent("b", project: "p2", updated: 10)],
                                         pinnedAt: [:], options: ListOptions())
    let (p1, p2) = (projects[0].id, projects[1].id)
    #expect(ProjectScope.step(from: nil, by: 1, in: projects) == p1)
    #expect(ProjectScope.step(from: p1, by: 1, in: projects) == p2)
    #expect(ProjectScope.step(from: p2, by: 1, in: projects) == p2)
    #expect(ProjectScope.step(from: p1, by: -1, in: projects) == nil)
    #expect(ProjectScope.step(from: nil, by: -1, in: projects) == nil)
    // A scope that vanished steps from 全部.
    #expect(ProjectScope.step(from: "gone", by: 1, in: projects) == p1)
    #expect(ProjectScope.step(from: nil, by: 1, in: []) == nil)
}

@Test func aStoredScopeComesBackOnlyWhileItsProjectIsListed() {
    let projects = ProjectScope.projects([agent("a", project: "p1", updated: 1)], pinnedAt: [:], options: ListOptions())
    let p1 = HostScope.key("p1", on: mac)
    #expect(ProjectScope.resolve(p1, in: projects) == p1)
    #expect(ProjectScope.resolve("", in: projects) == nil)
    #expect(ProjectScope.resolve(HostScope.key("gone", on: mac), in: projects) == nil)
    // Hidden since: it falls back to everything.
    let hidden = ProjectScope.projects([agent("a", project: "p1", updated: 1)], pinnedAt: [:],
                                       options: ListOptions(hiddenProjects: [p1]))
    #expect(ProjectScope.resolve(p1, in: hidden) == nil)
}
