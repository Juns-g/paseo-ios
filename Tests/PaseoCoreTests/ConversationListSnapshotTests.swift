import Foundation
import Observation
import os
import Testing
@testable import PaseoCore

private func conversation(_ id: String, project: String, workspace: String, at: Double,
                          model: String? = nil, parent: String? = nil) -> AgentSummary {
    AgentSummary(id: id, title: id, provider: "fixture-cli", model: model, cwd: ".", projectKey: project,
                 projectName: project, workspaceName: nil, status: "idle", bucket: .done, createdAt: at, updatedAt: at,
                 lastUserMessageAt: nil, lastError: nil, archivedAt: nil, workspaceId: workspace, branch: nil, labels: [:],
                 parentAgentId: parent, attentionReason: nil, modeId: nil, modes: [], thinkingOptionId: nil,
                 contextUsedTokens: nil, contextMaxTokens: nil, pendingPermissions: [])
}

@Test @MainActor func directoryDuplicatesDoNotNotifyOrRewriteTheCache() async throws {
    let host = HostConfig(id: UUID(), name: "Fixture", kind: .direct)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let cache = DiskCache(directory: directory)
    defer {
        cache.removeAll()
        SeenAttention.remove(for: host.id)
    }

    var original = conversation("item", project: "Sample", workspace: "desk", at: 1)
    original.bucket = .attention
    original.attentionReason = "finished"
    var seen = SeenAttention()
    seen.view(original)
    seen.save(for: host.id)

    var callbacks: [[AgentSummary]] = []
    var removals: [[String]] = []
    let session = HostSession(host: host, context: .init(routes: { [] }, clientId: "fixture",
        appVersion: "fixture", autoReconnect: { false }, allowsMutations: { false }, record: { _, _ in },
        agentsChanged: { callbacks.append($0); removals.append($1) }), cache: cache)
    session.handle(.agents(reset: true, upserts: [original], removals: []))
    session.handle(.pins(reset: true, pins: ["desk": 5, "completed": 8]))
    var archived = conversation("older", project: "Sample", workspace: "completed", at: 3)
    archived.archivedAt = 4
    session.receiveArchived([archived])
    session.receivePinnedAgents([archived])
    #expect(callbacks.count == 1)
    #expect(session.agents[original.id]?.hostID == host.id)
    #expect(session.agents[original.id]?.isUnread == false)

    let file = directory.appendingPathComponent("agents.json")
    for _ in 0..<150 {
        if cache.loadAgents().count == 1 && cache.loadPins()["desk"] == 5 { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    let written = try #require(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
        _ = (session.agents, session.agentsAreLive, session.archived, session.pinnedArchived, session.pinnedAt)
    } onChange: {
        notifications.withLock { $0 += 1 }
    }
    let revision = session.listRevision
    session.handle(.agents(reset: true, upserts: [original], removals: []))
    session.handle(.agents(reset: false, upserts: [original], removals: ["absent"]))
    session.handle(.agentDetail(original))
    session.handle(.agentDetail(archived))
    session.handle(.agents(reset: false, upserts: [archived], removals: []))
    session.receiveArchived([archived])
    session.receivePinnedAgents([archived])
    session.handle(.pins(reset: true, pins: ["desk": 5, "completed": 8]))
    session.handle(.pins(reset: false, pins: ["desk": 5, "absent": nil]))
    #expect(notifications.withLock { $0 } == 0)
    #expect(session.listRevision == revision)
    #expect(callbacks.count == 1)
    try await Task.sleep(for: .milliseconds(2_150))
    let after = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    #expect(after == written)

    original.updatedAt += 10
    session.handle(.agents(reset: false, upserts: [original], removals: []))
    #expect(notifications.withLock { $0 } == 1)
    #expect(callbacks.last?.first?.isUnread == true)
    session.handle(.agents(reset: false, upserts: [], removals: ["absent", original.id]))
    #expect(removals.last == [original.id])
    #expect(session.agents.isEmpty)
    session.stop(persisting: false)
}

@Test @MainActor func listSnapshotSharesScopeRowsAndMarksAndInvalidatesFromObservedInputs() throws {
    let suite = "list-snapshot-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = AppStore(appVersion: "fixture", hostStore: HostStore(defaults: defaults))
    let first = store.addTestSession(.init(id: UUID(), name: "Alpha", kind: .direct))
    let second = store.addTestSession(.init(id: UUID(), name: "Beta", kind: .direct))
    defer {
        for session in [first, second] {
            session.stop(persisting: false)
            LocalLists.remove(for: session.id)
        }
        defaults.removePersistentDomain(forName: suite)
    }

    let parent = conversation("parent", project: "Sample A", workspace: "desk", at: 20)
    let child = conversation("child", project: "Sample A", workspace: "desk", at: 15, parent: parent.id)
    let other = conversation("global match", project: "Sample B", workspace: "remote", at: 12, model: "relay:codex/gpt-fixture")
    first.handle(.agents(reset: true, upserts: [parent, child], removals: []))
    second.handle(.agents(reset: true, upserts: [other], removals: []))
    let parentRef = AgentRef(hostID: first.id, agentId: parent.id)
    let childRef = AgentRef(hostID: first.id, agentId: child.id)
    let parentKey = HostScope.key(parent.id, on: first.id)
    let project = HostScope.key(parent.projectKey, on: first.id)
    let otherKey = HostScope.key(other.id, on: second.id)
    let cache = ConversationListCache()
    func snapshot(_ options: ListOptions = .init()) -> ConversationListSnapshot {
        cache.snapshot(store: store, options: options, projectSelection: project)
    }
    func plan(_ view: ConversationListSnapshot, held: ConversationListSnapshot? = nil,
              collapsed: Set<String> = [], pinnedLimit: Int? = 5) -> ConversationListPlan {
        cache.plan(for: view, holding: held, collapsed: collapsed, collapsedFolders: [:], pinnedLimit: pinnedLimit)
    }

    let initial = snapshot()
    #expect(initial === snapshot())
    #expect(initial === snapshot(.init(query: "  ")))
    #expect(initial.scopedProject?.id == project && initial.titlePrefix == "Sample A · Alpha")
    #expect(initial.chips.first { $0.isSelected }?.id == project)
    #expect(initial.sections.flatMap(\.agents).map(\.id) == [parent.id])
    #expect(initial.rowDetails[parentKey]?.subAgents?.count == 1)
    #expect(initial.selectionHolder(for: childRef, in: plan(initial)) == parentRef)
    #expect(initial.selectionHolder(for: childRef, in: plan(initial, collapsed: ["finished"])) == nil)
    first.handle(.connection(status: "connected", error: nil))
    first.updateLocal { $0.collapsedSections.insert("finished") }
    #expect(initial === snapshot())
    let stablePlan = plan(initial)
    #expect(stablePlan === plan(initial))

    let searching = snapshot(.init(query: "global match"))
    #expect(searching.scope == project && searching.isSearching)
    #expect(searching.sections.flatMap(\.agents).map(\.key) == [otherKey])
    #expect(searching.rowDetails[otherKey]?.providerMark == "codex")
    #expect(searching.sections.first?.agents.first?.model == other.model)
    #expect(searching.projects == initial.projects)
    #expect(snapshot(.init(host: second.id)).scope == nil)

    let beforeCatalog = snapshot()
    let changed = OSAllocatedUnfairLock(initialState: false)
    withObservationTracking {
        #expect(cache.snapshot(store: store, options: .init(), projectSelection: project) === beforeCatalog)
    } onChange: {
        changed.withLock { $0 = true }
    }
    let alias = ProviderInfo(id: parent.provider, label: "Fixture", baseProvider: "claude", status: "ready",
                             enabled: true, modes: [], models: [])
    first.rememberProviderBases([alias])
    #expect(changed.withLock { $0 })
    let afterCatalog = snapshot()
    #expect(afterCatalog !== beforeCatalog)
    #expect(afterCatalog.rowDetails[parentKey]?.providerMark == ModelReference.mark(provider: parent.provider, baseProvider: "claude"))
    #expect(afterCatalog.providerMarks[parent.provider] == afterCatalog.rowDetails[parentKey]?.providerMark)
    first.rememberProviderBases([alias])
    #expect(snapshot() === afterCatalog)

    first.handle(.pins(reset: false, pins: ["desk": 100]))
    let pinned = snapshot()
    #expect(pinned.sections.first?.kind == .pinned)
    #expect(pinned.selectionHolder(for: childRef, in: plan(pinned)) == parentRef)
    #expect(pinned.selectionHolder(for: childRef, in: plan(pinned, collapsed: ["pinned"])) == nil)

    let folder = try #require(AgentFolder(id: "draft", name: "Draft", updatedAt: 30))
    var moved = child
    moved.folderProject = .init(projectKey: child.projectKey)
    moved.folder = folder
    first.handle(.agents(reset: false, upserts: [moved], removals: []))
    let grouped = snapshot(.init(grouping: .project))
    #expect(grouped.rowDetails[parentKey]?.subAgents == nil)
    #expect(grouped.rowDetails[HostScope.key(child.id, on: first.id)]?.parentTitle == parent.displayTitle)
    #expect(grouped.sections.contains { if case .folder = $0.kind { return true }; return false })
    #expect(grouped.selectionHolder(for: childRef, in: plan(grouped)) == nil)
    let held = plan(grouped, held: pinned).sections.flatMap(\.agents)
    #expect(held.map(\.id) == [parent.id, child.id])

    first.updateLocal { $0.hiddenAgents[child.id] = child.displayTitle }
    let hidden = snapshot()
    #expect(hidden.sections.flatMap(\.agents).map(\.id) == [parent.id])
    var unread = parent
    unread.updatedAt = 40
    unread.bucket = .attention
    first.handle(.agents(reset: false, upserts: [unread], removals: []))
    let newAttention = snapshot()
    #expect(newAttention.chips.first { $0.id == project }?.attention == .unread)
    #expect(snapshot(.init(filter: .unread)).sections.flatMap(\.agents).map(\.id) == [parent.id])
}
