import Foundation
import Testing
@testable import PaseoCore

private func conversation(_ id: String, host: UUID, project: String? = "project-a",
                          workspace: String = "workspace-a", at: Double = 10, folder: AgentFolder? = nil) -> AgentSummary {
    var agent = AgentSummary(id: id, title: id, provider: "codex", model: nil, cwd: "/home/demo/repo",
                             projectKey: project ?? "paseo:standalone", projectName: "Demo", workspaceName: nil,
                             status: "idle", bucket: .done, createdAt: 1, updatedAt: at, labels: [:], modes: [],
                             pendingPermissions: [], hostID: host)
    agent.workspaceId = workspace
    agent.folderProject = AgentFolderProject(projectKey: project)
    agent.folder = folder
    return agent
}

@Test func folderValidationAndLegacyCacheRoundTrip() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let cache = DiskCache(directory: dir)
    defer { cache.removeAll() }
    let folder = try #require(AgentFolder(id: "folder-a", name: "  Demo Folder  ", colorIndex: 8,
                                         customColor: "#aB12Cd", updatedAt: 1_767_225_600_123))
    let agent = conversation("task-a", host: UUID(), folder: folder)
    cache.saveAgents([agent])
    for _ in 0..<40 {
        if !cache.loadAgents().isEmpty { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(cache.loadAgents() == [agent])
    #expect(cache.loadAgents().first?.folder?.name == "Demo Folder")
    #expect(cache.loadAgents().first?.folder?.updatedAt == 1_767_225_600_123)

    let data = try JSONEncoder().encode(agent)
    var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    legacy.removeValue(forKey: "folder")
    legacy.removeValue(forKey: "folderProject")
    let decoded = try JSONDecoder().decode(AgentSummary.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(decoded.folder == nil && decoded.folderProject == nil)
    let bad: [[String: Any]] = [
        ["id": "", "name": "Demo", "updatedAt": 0],
        ["id": String(repeating: "x", count: 129), "name": "Demo", "updatedAt": 0],
        ["id": "folder-a", "name": " \n ", "updatedAt": 0],
        ["id": "folder-a", "name": String(repeating: "x", count: 81), "updatedAt": 0],
        ["id": "folder-a", "name": "Demo", "colorIndex": 0, "updatedAt": 0],
        ["id": "folder-a", "name": "Demo", "colorIndex": 2.5, "updatedAt": 0],
        ["id": "folder-a", "name": "Demo", "customColor": "#ABC", "updatedAt": 0],
        ["id": "folder-a", "name": "Demo", "updatedAt": "0"],
    ]
    for invalid in bad {
        legacy["folder"] = invalid
        let list = try JSONSerialization.data(withJSONObject: [
            legacy, JSONSerialization.jsonObject(with: data),
        ])
        #expect(try JSONDecoder().decode([AgentSummary].self, from: list).map(\.folder) == [nil, folder])
    }
}

@Test func sharedFolderScopeAndPresentationConverge() throws {
    let host = UUID(), otherHost = UUID()
    func folder(_ name: String, _ at: Double) throws -> AgentFolder {
        try #require(AgentFolder(id: "shared", name: name, updatedAt: at))
    }
    let early = conversation("task-d", host: host, at: 999_999, folder: try folder("Stale", 200))
    let older = conversation("task-c", host: host, at: 30, folder: try folder("Older", 201))
    let tied = conversation("task-a", host: host, at: 50, folder: try folder("Tied", 201))
    let winner = conversation("task-b", host: host, at: 50, folder: try folder("Winner", 201))
    let foreign = conversation(winner.id, host: otherHost, folder: try folder("Other host", 10_000))
    let neighbor = conversation("task-e", host: host, project: "project-b", folder: try folder("Other project", 10_000))
    let standalone = conversation("task-f", host: host, project: nil, folder: try folder("Standalone", 10_000))
    var secondStandalone = standalone
    secondStandalone.id = "task-g"
    secondStandalone.cwd = "/home/demo/other"
    let key = try #require(winner.folderKey)
    let scope = [early, older, tied, winner, foreign, neighbor, standalone, secondStandalone]
    let result = AgentFolderGroup.resolve(scope)
    #expect(result == AgentFolderGroup.resolve(scope.reversed()))
    #expect(result.count == 4)
    #expect(result[key]?.folder.name == "Winner")
    #expect(result[key]?.count == 4)
    #expect(standalone.folderKey == secondStandalone.folderKey)
    #expect(AgentFolderGroup.targets(for: key, in: scope + [winner]) == ["task-a", "task-b", "task-c", "task-d"])
}

@Test func folderBlocksUseHiddenPresentationAndPreserveWorkspaceRowsAndPins() throws {
    let host = UUID()
    let folder = try #require(AgentFolder(id: "shared", name: "Draft", updatedAt: 10))
    let renamed = try #require(AgentFolder(id: "shared", name: "Renamed", colorIndex: 2, updatedAt: 20))
    let otherFolder = try #require(AgentFolder(id: "other", name: "Other", updatedAt: 10))
    let lead = conversation("task-a", host: host, at: 60, folder: folder)
    let sibling = conversation("task-b", host: host, at: 30, folder: folder)
    let hidden = conversation("task-c", host: host, workspace: "workspace-hidden", at: 1, folder: renamed)
    let loose = conversation("task-d", host: host, at: 25)
    var explicit = conversation("task-e", host: host, at: 10, folder: otherFolder)
    explicit.parentAgentId = lead.id
    let different = conversation("task-g", host: host, at: 9, folder: otherFolder)
    let pinned = conversation("task-f", host: host, workspace: "workspace-pinned", at: 40, folder: folder)
    let agents = [lead, sibling, hidden, loose, explicit, different, pinned]
    let options = ListOptions(hiddenAgents: [hidden.key], project: lead.scopedProjectKey)
    let family = ListArrangement.family(agents, options: options)
    #expect(family.holder(of: sibling)?.key == lead.key)
    #expect(family.holder(of: loose)?.key == lead.key)
    #expect(family.holder(of: explicit)?.key == lead.key && family.holder(of: different) == nil)
    let pin = try #require(pinned.pinKey)
    let sections = ListArrangement.sections(agents, pinnedAt: [pin: 1], options: options)
    #expect(sections.map(\.title) == ["置顶", "Renamed", "Other"])
    #expect(sections.flatMap(\.agents).map(\.id) == ["task-f", "task-a", "task-g"])
    var filtered = options
    filtered.query = "task-a"
    #expect(ListArrangement.sections(agents, pinnedAt: [pin: 1], options: filtered).map(\.title) == ["Renamed"])
    var grouped = options
    grouped.grouping = .project
    let projectSections = ListArrangement.sections(agents, pinnedAt: [pin: 1], options: grouped)
    #expect(projectSections.map(\.title) == ["置顶", "Demo", "Renamed", "Other"])
    #expect(projectSections[2].parentSectionID == projectSections[1].id)
    #expect(projectSections.flatMap(\.agents) == sections.flatMap(\.agents))
}

@Test func folderWritesRequireAllThreeGates() throws {
    #expect(AgentFolderAccess.canWrite(supported: true, writable: true, connected: true))
    #expect(!AgentFolderAccess.canWrite(supported: false, writable: true, connected: true))
    #expect(!AgentFolderAccess.canWrite(supported: true, writable: false, connected: true))
    #expect(!AgentFolderAccess.canWrite(supported: true, writable: true, connected: false))
    let old = Data(#"{"transport":"direct","sdkVersion":"0.22.0","canPin":false,"canMarkUnread":false}"#.utf8)
    #expect(try !JSONDecoder().decode(ServerInfo.self, from: old).supportsFolders)
}

@Test func providerArtworkAliasesPreserveExplicitProviderAndModelFallback() {
    let expected = [
        "agy": "antigravity", "AGY-cli": "antigravity", "omp-acp": "omp", "omp-demo": "omp",
        "codex-acp": "codex", "claude-demo": "claude", "traecli": "trae", "traex": "trae",
        "trae-demo": "trae", "DSH": "deepseek", "DeepSeek-v3": "deepseek", "gemini": "gemini",
    ]
    for (provider, mark) in expected {
        #expect(ModelReference.mark(provider: provider, baseProvider: "acp", model: "example-model") == mark)
    }
    #expect(ModelReference.mark(provider: "agy", baseProvider: "claude", model: "gpt-demo") == "claude")
    #expect(ModelReference.mark(provider: "custom-fixture", model: "custom-fixture:route/gemini-demo") == "gemini")
    #expect(ModelReference.mark(provider: "custom-fixture", aliases: ["example/gpt-demo"]) == "codex")
    #expect(ModelReference.mark(provider: "custom-fixture") == "custom-fixture")
}

@Test func emptyAndFoldersOnlyProjectsUseReachableControlRows() throws {
    let host = UUID()
    let folder = try #require(AgentFolder(id: "drafts", name: "Drafts", updatedAt: 10))
    let member = conversation("folder-only", host: host, at: 30, folder: folder)
    let options = ListOptions(grouping: .project)
    let sectionID = "project:\(member.scopedProjectKey)"
    let folderID = try #require(member.folderKey?.id)

    func plan(_ agents: [AgentSummary], collapsed: Set<String> = [], folders: Set<String> = [],
              pins: [String: Double] = [:]) -> [ListRenderSection] {
        let sections = ListArrangement.sections(agents, pinnedAt: pins, options: options)
        return ListArrangement.renderPlan(sections, collapsed: collapsed,
                                          collapsedFolders: [host: folders], pinnedLimit: 5)
    }
    #expect(plan([]).isEmpty)
    let expanded = plan([member])
    #expect(expanded.map(\.id) == [sectionID, folderID])
    #expect(expanded.map(\.header) == [.row, .section])
    #expect(expanded[0].section.projectRowCount == 1)
    #expect(expanded[1].agents.map(\.id) == [member.id])

    // A folder move during the More dialog retains the old row's parent until the dialog closes.
    var moved = member
    moved.folder = nil
    let held = ListArrangement.holding(ListArrangement.sections([moved], pinnedAt: [:], options: options),
                                       in: expanded.map(\.section))
    let heldPlan = ListArrangement.renderPlan(held, collapsed: [], collapsedFolders: [:], pinnedLimit: 5)
    #expect(heldPlan.map(\.id) == [sectionID, folderID])
    #expect(heldPlan.map(\.header) == [.row, .section])
    #expect(heldPlan.flatMap(\.agents) == [moved])

    let closedProject = plan([member], collapsed: [sectionID])
    #expect(closedProject.map(\.id) == [sectionID])
    #expect(closedProject.first?.header == .row && closedProject.first?.isCollapsed == true)

    let closedFolder = plan([member], folders: [folderID])
    #expect(closedFolder.map(\.id) == [sectionID, folderID])
    #expect(closedFolder.map(\.header) == [.row, .row])
    #expect(closedFolder.last?.isCollapsed == true)
    #expect(closedFolder.flatMap(\.agents).isEmpty)

    let pin = try #require(member.pinKey)
    let pinned = plan([member], pins: [pin: 1])
    #expect(pinned.map(\.header) == [.section, .row, .row])
    #expect(pinned.flatMap(\.agents).map(\.id) == [member.id])
    if case .folder(let group) = pinned.last?.section.kind { #expect(group.count == 1) }
    else { Issue.record("A pinned-only folder lost its control row") }
}

@Test func mixedProjectRenderPlanKeepsPinsFoldersAndLooseRowsDistinct() throws {
    let host = UUID()
    let folder = try #require(AgentFolder(id: "drafts", name: "Drafts", updatedAt: 10))
    let pinned = conversation("pinned", host: host, workspace: "pin", at: 55, folder: folder)
    let member = conversation("folder-member", host: host, workspace: "folder", at: 40, folder: folder)
    let loose = conversation("loose", host: host, workspace: "loose", at: 50)
    var archived = conversation("archive", host: host, workspace: "archive", at: 10, folder: folder)
    archived.archivedAt = 10
    let pin = try #require(pinned.pinKey)
    let sectionID = "project:\(member.scopedProjectKey)"
    let folderID = try #require(member.folderKey?.id)

    func plan(_ agents: [AgentSummary], _ options: ListOptions, collapsed: Set<String> = []) -> [ListRenderSection] {
        let sections = ListArrangement.sections(agents, pinnedAt: [pin: 1], options: options,
                                                folderSource: [pinned, member, loose, archived])
        return ListArrangement.renderPlan(sections, collapsed: collapsed, collapsedFolders: [:], pinnedLimit: 5)
    }
    let live = [pinned, member, loose]
    let options = ListOptions(grouping: .project)
    let expanded = plan(live, options)
    #expect(expanded.map(\.id) == ["pinned", sectionID, folderID, "project-loose:\(member.scopedProjectKey)"])
    #expect(expanded.map(\.header) == [.section, .row, .section, .none])
    #expect(expanded[1].section.projectRowCount == 2)
    if case .folder(let group) = expanded[2].section.kind { #expect(group.count == 3) }
    else { Issue.record("The folder lost its member count") }
    #expect(expanded.flatMap(\.agents).map(\.id) == [pinned.id, member.id, loose.id])
    #expect(plan(live, options, collapsed: [sectionID]).flatMap(\.agents).map(\.id) == [pinned.id])
    #expect(plan(live, ListOptions()).flatMap(\.agents).map(\.id) == [pinned.id, member.id, loose.id])

    let filtered = plan(live, ListOptions(grouping: .project, query: "loose", hiddenAgents: [pinned.key]))
    #expect(filtered.map(\.header) == [.section])
    #expect(filtered.flatMap(\.agents).map(\.id) == [loose.id])
    let archivePlan = plan([archived], ListOptions(grouping: .project, filter: .archived))
    #expect(archivePlan.map(\.header) == [.row, .section])
    #expect(archivePlan.flatMap(\.agents).map(\.id) == [archived.id])
}

@Test func folderBrowserSeparatesHostsAndOffersOnlyLooseSessionsInTheSameProject() throws {
    let a = UUID(), b = UUID()
    let folder = try #require(AgentFolder(id: "same", name: "Demo", updatedAt: 1))
    let member = conversation("member", host: a, folder: folder)
    let other = conversation("member", host: b, folder: folder)
    let loose = conversation("fresh", host: a)
    let hidden = conversation("hidden", host: a, folder: folder)
    let hiddenProject = conversation("not-listed", host: a, project: "secret", folder: folder)
    var archived = conversation("old", host: a)
    archived.archivedAt = 2
    let all = [member, member, hidden, hiddenProject, other, archived, loose,
               conversation("elsewhere", host: a, project: "other"), conversation("also", host: b)]
    let exclusions: (agents: Set<String>, projects: Set<String>) = ([hidden.key], [hiddenProject.scopedProjectKey])
    let index = AgentFolderIndex(agents: all, host: nil, hidden: exclusions)
    #expect(index.groups.count == 2)
    let group = try #require(index.groups.first { $0.key.hostID == a })
    #expect(group.count == 1)
    #expect(index.members[group.key]?.map(\.key) == [member.key])
    #expect(index.candidates(for: group).map(\.key) == [loose.key])
    let filtered = AgentFolderIndex(agents: all, host: b, hidden: exclusions)
    #expect(filtered.groups.map(\.key) == [other.folderKey!])
    #expect(filtered.candidates(for: nil).map(\.id) == ["also"])
}
