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
    #expect(grouped.rowDetails[parentKey]?.subAgents?.count == 1)
    let childSearch = snapshot(.init(query: child.id))
    #expect(childSearch.rowDetails[HostScope.key(child.id, on: first.id)]?.memberHint == "↳ \(parent.displayTitle)")
    #expect(grouped.selectionHolder(for: childRef, in: plan(grouped)) == parentRef)
    let held = plan(grouped, held: pinned).sections.flatMap(\.agents)
    #expect(held.map(\.id) == [parent.id])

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

@Test @MainActor func qualifiedFamilyStaysGlobalAcrossProjectionAndParentPagination() throws {
    let suite = "family-projection-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = AppStore(appVersion: "fixture", hostStore: HostStore(defaults: defaults))
    let alpha = store.addTestSession(.init(id: UUID(), name: "Alpha", routes: []))
    let beta = store.addTestSession(.init(id: UUID(), name: "Beta", routes: [], serverId: "beta"))
    defer {
        for session in [alpha, beta] {
            session.stop(persisting: false)
            LocalLists.remove(for: session.id)
        }
        defaults.removePersistentDomain(forName: suite)
    }

    let folder = try #require(AgentFolder(id: "drafts", name: "Drafts", updatedAt: 10))
    var parent = conversation("same-id", project: "Atlas", workspace: "desk", at: 10, model: "lead-model")
    parent.workspaceName = "Workspace name"
    parent.folderProject = .init(projectKey: parent.projectKey)
    parent.folder = folder
    let lookalike = conversation(parent.id, project: "Other", workspace: "unrelated", at: 25)
    var child = conversation("Remote work", project: "Other", workspace: "also unrelated", at: 60, parent: parent.id)
    child.provider = "fixture-remote"
    child.parentServerId = "alpha"
    child.bucket = .needsInput
    child.workspaceName = "Shared remote name"
    var implicit = conversation("Implicit work", project: "Elsewhere", workspace: "desk", at: 30)
    implicit.workspaceName = parent.workspaceName
    var orphan = conversation("Missing parent", project: "Orphans", workspace: "pinned-orphan", at: 50, parent: "missing")
    orphan.bucket = .running
    let parentRef = AgentRef(hostID: alpha.id, agentId: parent.id)
    let childRef = AgentRef(hostID: beta.id, agentId: child.id)
    let parentKey = HostScope.key(parent.id, on: alpha.id)
    let childKey = HostScope.key(child.id, on: beta.id)
    let implicitKey = HostScope.key(implicit.id, on: alpha.id)
    let orphanProject = HostScope.key(orphan.projectKey, on: beta.id)
    let cache = store.listCache
    func snapshot(_ options: ListOptions = .init(grouping: .none), project: String = "") -> ConversationListSnapshot {
        cache.snapshot(store: store, options: options, projectSelection: project)
    }
    func external(_ snapshot: ConversationListSnapshot) -> [String] {
        snapshot.sections.last.flatMap { $0.kind == .externalChildren ? $0.agents.map(\.id) : nil } ?? []
    }
    defer { beta.handle(.pins(reset: true, pins: [:])) }
    beta.handle(.pins(reset: true, pins: ["pinned-orphan": 100]))
    beta.handle(.agents(reset: true, upserts: [lookalike, child, orphan], removals: []))
    let initial = snapshot()
    #expect(external(initial) == [child.id, orphan.id])
    #expect(initial.rowDetails[childKey]?.memberHint == "子任务")
    #expect(try store.route(childRef) === beta)

    // A later page can arrive before the server identity has been learned on this device.
    alpha.handle(.agents(reset: false, upserts: [parent, implicit], removals: []))
    let unknownServer = snapshot()
    #expect(external(unknownServer) == [child.id, orphan.id])
    var identifiedHost = alpha.host
    identifiedHost.serverId = "alpha"
    alpha.update(identifiedHost)
    let linked = snapshot()
    #expect(linked !== unknownServer && linked === snapshot())
    #expect(linked.sections.first?.agents.first?.ref == parentRef)
    #expect(linked.sections.first?.agents.first?.updatedAt == parent.updatedAt)
    #expect(linked.sections.first?.agents.first?.model == parent.model)
    #expect(linked.rowDetails[parentKey]?.activityAt == child.updatedAt)
    #expect(linked.rowDetails[parentKey]?.subAgents == .init(count: 2, needsInput: 1, isWorkspace: true))
    #expect(external(linked) == [orphan.id] && !linked.sections.contains { $0.kind == .pinned })
    let openedParent = try #require(store.agent(parentRef))
    let openedChild = try #require(store.agent(childRef))
    #expect(store.folded.children(of: openedParent).first?.ref == childRef)
    #expect(store.folded.parent(of: openedChild)?.ref == parentRef)
    #expect(store.folded.rollup(of: openedParent) == linked.rowDetails[parentKey]?.subAgents)

    let parentProject = HostScope.key(parent.projectKey, on: alpha.id)
    let childProject = HostScope.key(child.projectKey, on: beta.id)
    let scoped = snapshot(.init(grouping: .project, host: alpha.id), project: parentProject)
    #expect(scoped.sections.contains { if case .folder = $0.kind { return true }; return false })
    #expect(scoped.rowDetails[parentKey]?.subAgents == linked.rowDetails[parentKey]?.subAgents)
    let onlyBeta = snapshot(.init(grouping: .status, provider: child.provider, host: beta.id), project: childProject)
    #expect(onlyBeta.sections.map(\.kind) == [.externalChildren] && external(onlyBeta) == [child.id])
    #expect(onlyBeta.rowDetails[childKey]?.memberHint == "↳ Workspace name")
    let onlyImplicit = snapshot(project: HostScope.key(implicit.projectKey, on: alpha.id))
    #expect(onlyImplicit.sections.map(\.kind) == [.externalChildren] && external(onlyImplicit) == [implicit.id])
    #expect(onlyImplicit.rowDetails[implicitKey]?.memberHint == "↳ Workspace name")
    let onlyOrphan = snapshot(project: orphanProject)
    let collapsed = cache.plan(for: onlyOrphan, holding: nil, collapsed: [], collapsedFolders: [:], pinnedLimit: 5)
    #expect(collapsed.sections.first?.header == .row && collapsed.sections.first?.isCollapsed == true)
    let expanded = cache.plan(for: onlyOrphan, holding: nil, collapsed: [], collapsedFolders: [:], pinnedLimit: 5, showsExternalChildren: true)
    #expect(expanded.sections.first?.agents.first?.id == orphan.id)
    #expect(ListArrangement.holding(linked.sections, in: initial.sections).last?.kind == .externalChildren)

    let search = snapshot(.init(query: child.id), project: parentProject)
    #expect(search.sections.flatMap(\.agents).map(\.ref) == [childRef])
    #expect(search.rowDetails[childKey]?.title == child.id && search.rowDetails[childKey]?.hostBadge == "Beta")
    #expect(snapshot(.init(filter: .needsInput)).sections.flatMap(\.agents).map(\.ref) == [childRef])
    let collaborator = snapshot(.init(query: implicit.id))
    #expect(collaborator.rowDetails[implicitKey]?.title == implicit.id)
    #expect(collaborator.rowDetails[implicitKey]?.memberHint == "↳ Workspace name")

    var archived = child
    archived.archivedAt = 70
    beta.handle(.agents(reset: false, upserts: [archived], removals: []))
    beta.receiveArchived([archived])
    let archive = snapshot(.init(filter: .archived))
    #expect(archive.sections.flatMap(\.agents).map(\.ref) == [childRef])
    #expect(archive.rowDetails[childKey]?.title == child.id && archive.rowDetails[childKey]?.memberHint == "↳ Workspace name")
    #expect(store.folded.children(of: openedParent).map(\.id) == [implicit.id])
    beta.handle(.agents(reset: false, upserts: [child], removals: []))
    store.setEnabled(false, for: alpha.id)
    let disabled = snapshot()
    #expect(external(disabled) == [child.id, orphan.id])
    #expect(disabled.rowDetails[childKey]?.memberHint == "子任务")
}
