// Adapted from monocode-native/mobile/src/features/workspace/WorkspaceDrawer.tsx and lastPlace.ts,
// and monocode-native/src/features/projects/model/recents.ts
// (MIT, Copyright (c) 2026 Nick and contributors).
import Foundation

/// One project as the project switcher lists it: a host's `projectKey`, with what its conversations
/// are doing. Its id is `AgentSummary.scopedProjectKey`, the same key project sections and the
/// hidden-projects list use.
public struct ProjectSummary: Identifiable, Equatable, Sendable {
    public var id: String
    public var projectKey: String
    public var name: String
    public var hostID: UUID?
    /// The rows the list shows in this project's scope (sub-agents and workspace siblings fold).
    public var count: Int
    public var running: Int
    public var needsInput: Int
    public var unread: Int
    /// The newest `updatedAt` among its conversations (milliseconds since 1970).
    public var latest: Double
    /// One of its workspaces is pinned: it goes first, as the desktop rail's pinned projects.
    public var isPinned: Bool

    public init(id: String, projectKey: String, name: String, hostID: UUID?, count: Int, running: Int, needsInput: Int,
                unread: Int, latest: Double, isPinned: Bool) {
        self.id = id
        self.projectKey = projectKey
        self.name = name
        self.hostID = hostID
        self.count = count
        self.running = running
        self.needsInput = needsInput
        self.unread = unread
        self.latest = latest
        self.isPinned = isPinned
    }

    /// Something there wants the user: a question or approval, or a reply not yet read.
    public var wantsAttention: Bool { needsInput > 0 || unread > 0 }
}

/// The conversation list's project scope: everything (`nil`), or one project's conversations
/// (a `scopedProjectKey`). Monocode's phone drawer switches the screen to one project; its desktop
/// rail orders projects pinned first, then by when they were last used.
public enum ProjectScope {
    /// The projects the list can be scoped to, pinned ones first, then by latest activity (newest
    /// first), then by name. Hidden conversations and projects and the host filter apply, as in the
    /// list; the status filter, search and provider filter don't (a project doesn't vanish because
    /// nothing in it is unread right now).
    public static func projects(_ agents: some Collection<AgentSummary>, pinnedAt: [String: Double],
                                options: ListOptions) -> [ProjectSummary] {
        var base = options
        base.filter = .all
        base.query = ""
        base.provider = nil
        base.project = nil
        let listed = agents.filter { ListArrangement.isListed($0, base) }
        let family = SubAgentFamily(listed, foldsWorkspaces: true, respectsFolders: true)
        var order: [String] = []
        var byKey: [String: ProjectSummary] = [:]
        for agent in listed {
            let key = agent.scopedProjectKey
            var project = byKey[key] ?? {
                order.append(key)
                return ProjectSummary(id: key, projectKey: agent.projectKey, name: agent.projectName, hostID: agent.hostID,
                                      count: 0, running: 0, needsInput: 0, unread: 0, latest: 0, isPinned: false)
            }()
            // A row unless something in the same project holds it (the scoped list folds only within it).
            if family.holder(of: agent).map({ $0.scopedProjectKey != key }) ?? true { project.count += 1 }
            if agent.bucket == .running { project.running += 1 }
            if agent.bucket == .needsInput { project.needsInput += 1 }
            if agent.isUnread { project.unread += 1 }
            project.latest = max(project.latest, agent.updatedAt)
            if let pin = agent.pinKey, pinnedAt[pin] != nil { project.isPinned = true }
            byKey[key] = project
        }
        return order.compactMap { byKey[$0] }.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            if lhs.latest != rhs.latest { return lhs.latest > rhs.latest }
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame ? lhs.id < rhs.id : comparison == .orderedAscending
        }
    }

    /// The scope a stored value stands for: that project while it is still listed, else everything
    /// (Monocode's last place opens again only if it is still there). An empty value is everything.
    public static func resolve(_ stored: String, in projects: [ProjectSummary]) -> String? {
        stored.isEmpty || !projects.contains(where: { $0.id == stored }) ? nil : stored
    }

    /// The scope one step along the switcher's order (全部, then `projects`): `step` -1 is the one
    /// before, +1 the one after. It stops at either end, as pages do, rather than wrapping. A scope
    /// that is no longer listed steps from 全部.
    public static func step(from current: String?, by step: Int, in projects: [ProjectSummary]) -> String? {
        let scopes: [String?] = [nil] + projects.map(\.id)
        let index = scopes.firstIndex(of: current) ?? 0
        return scopes[min(max(index + step, 0), scopes.count - 1)]
    }
}
