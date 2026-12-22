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
    var different = conversation("task-e", host: host, at: 10, folder: otherFolder)
    different.parentAgentId = lead.id
    let pinned = conversation("task-f", host: host, workspace: "workspace-pinned", at: 40, folder: folder)
    let agents = [lead, sibling, hidden, loose, different, pinned]
    let options = ListOptions(hiddenAgents: [hidden.key], project: lead.scopedProjectKey)
    let family = ListArrangement.family(agents, options: options)
    #expect(family.holder(of: sibling)?.key == lead.key)
    #expect(family.holder(of: loose) == nil && family.holder(of: different) == nil)
    let pin = try #require(pinned.pinKey)
    let sections = ListArrangement.sections(agents, pinnedAt: [pin: 1], options: options)
    #expect(sections.map(\.title) == ["置顶", "Renamed", "Other", "已完成"])
    #expect(sections.flatMap(\.agents).map(\.id) == ["task-f", "task-a", "task-e", "task-d"])
    var filtered = options
    filtered.query = "task-a"
    #expect(ListArrangement.sections(agents, pinnedAt: [pin: 1], options: filtered).map(\.title) == ["Renamed"])
    var grouped = options
    grouped.grouping = .project
    let projectSections = ListArrangement.sections(agents, pinnedAt: [pin: 1], options: grouped)
    #expect(projectSections.map(\.title) == ["置顶", "Demo", "Renamed", "Other", ""])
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
