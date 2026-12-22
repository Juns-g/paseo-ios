// The parent rule follows paseo/packages/protocol/src/agent-labels.ts (getParentAgentIdFromLabels,
// getParentAddressFromLabels) and packages/app/src/utils/agent-snapshots.ts (a parent counts only on the
// same server), Apache-2.0, Copyright (c) 2025-present Mohamed Boudra. The bridge applies the SDK's own
// helper; this is the same rule for agents read back from the disk cache, and for tests.
import Foundation

public enum ParentLink {
    public static let agentLabel = "paseo.parent-agent-id"
    public static let serverLabel = "paseo.parent-server-id"

    /// The parent agent id when it lives on this host: the label trimmed (empty means none); an absent
    /// or empty server label means the same host; a server label naming another daemon is not a parent here.
    public static func parentID(agentLabel: String?, serverLabel: String?, hostServerId: String?) -> String? {
        guard let id = agentLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else { return nil }
        guard let server = serverLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !server.isEmpty else { return id }
        return server == hostServerId ? id : nil
    }
}

/// Sub-agents in the conversation list, as the official app treats them: a child is not a row of its
/// own while its parent is there to hold it; the parent row says how many it has and whether any is
/// working or waiting. A child whose parent isn't loaded (archived, or past the listed pages) stays a
/// normal row, so nothing becomes unreachable.
///
/// With `foldsWorkspaces`, conversations of one workspace also fold into one row, as the official
/// sidebar lists a workspace once with its agents as tabs: the newest that isn't a held child leads
/// (so a parent outranks its own children), the others fold under it. No workspace id, no folding.
public struct SubAgentFamily: Sendable {
    /// What a holding row says about what it holds.
    public struct Rollup: Equatable, Sendable {
        public var count = 0
        public var running = 0
        public var needsInput = 0
        /// Some of them are workspace siblings rather than sub-agents.
        public var isWorkspace = false

        public init(count: Int = 0, running: Int = 0, needsInput: Int = 0, isWorkspace: Bool = false) {
            self.count = count
            self.running = running
            self.needsInput = needsInput
            self.isWorkspace = isWorkspace
        }

        private var noun: String { isWorkspace ? "会话" : "子任务" }

        /// "13 个子任务", "子任务 2 运行中", or "子任务 1 待处理" (waiting outranks working); "3 个会话"
        /// and so on for a workspace.
        public var text: String {
            if needsInput > 0 { return "\(noun) \(needsInput) 待处理" }
            if running > 0 { return "\(noun) \(running) 运行中" }
            return "\(count) 个\(noun)"
        }

        /// The pill over a conversation: "子任务 13" or "同工作区 3".
        public var title: String { "\(isWorkspace ? "同工作区" : "子任务") \(count)" }

        /// What a list row shows after its symbol: "13", "2 运行中" or "1 待处理".
        public var compactText: String {
            if needsInput > 0 { return "\(needsInput) 待处理" }
            if running > 0 { return "\(running) 运行中" }
            return "\(count)"
        }
    }

    /// Folded key → the key of the row holding it (its parent, or its workspace's lead), across hosts
    /// (`AgentSummary.key`).
    private var holders: [String: String] = [:]
    /// Holder key → what it holds directly.
    private var held: [String: [AgentSummary]] = [:]
    /// Keys folded as workspace siblings rather than as children.
    private var siblings: Set<String> = []
    private var agents: [String: AgentSummary] = [:]

    private struct Workspace: Hashable {
        let key: String
        let folder: AgentFolderKey?
    }

    /// `agents` are every host's loaded, unarchived conversations.
    public init(_ agents: some Collection<AgentSummary>, foldsWorkspaces: Bool = false, respectsFolders: Bool = false) {
        for agent in agents where !agent.isArchived {
            self.agents[agent.key] = agent
        }
        for agent in self.agents.values {
            guard let parent = Self.parentKey(of: agent), parent != agent.key, let parentAgent = self.agents[parent],
                  !respectsFolders || parentAgent.folderKey == agent.folderKey else { continue }
            holders[agent.key] = parent
        }
        if foldsWorkspaces {
            let open = self.agents.values.filter { holders[$0.key] == nil }
            var leads: [Workspace: AgentSummary] = [:]
            for agent in open {
                guard let pin = agent.pinKey else { continue }
                let workspace = Workspace(key: pin, folder: respectsFolders ? agent.folderKey : nil)
                if let lead = leads[workspace], !Self.outranks(agent, lead) { continue }
                leads[workspace] = agent
            }
            for agent in open {
                guard let pin = agent.pinKey,
                      let lead = leads[Workspace(key: pin, folder: respectsFolders ? agent.folderKey : nil)],
                      lead.key != agent.key else { continue }
                holders[agent.key] = lead.key
                siblings.insert(agent.key)
            }
        }
        for (member, holder) in holders {
            held[holder, default: []].append(self.agents[member]!)
        }
    }

    /// Newer first; the key settles a tie, so the lead doesn't flip between updates.
    private static func outranks(_ lhs: AgentSummary, _ rhs: AgentSummary) -> Bool {
        lhs.updatedAt != rhs.updatedAt ? lhs.updatedAt > rhs.updatedAt : lhs.key < rhs.key
    }

    public static func parentKey(of agent: AgentSummary) -> String? {
        agent.parentAgentId.map { HostScope.key($0, on: agent.hostID) }
    }

    /// The child's parent while it is loaded and unarchived.
    public func parent(of agent: AgentSummary) -> AgentSummary? {
        Self.parentKey(of: agent).flatMap { agents[$0] }.flatMap { $0.key == agent.key ? nil : $0 }
    }

    /// The row an agent folds under: its parent, or its workspace's lead. Nil for a row of its own.
    public func holder(of agent: AgentSummary) -> AgentSummary? {
        holders[agent.key].flatMap { agents[$0] }
    }

    /// Everything folded under a row, its members' own children included (a parent folded under its
    /// workspace's lead brings its children along).
    private func members(of agent: AgentSummary) -> [AgentSummary] {
        var seen: Set<String> = [agent.key]
        var result: [AgentSummary] = []
        var queue = held[agent.key] ?? []
        while let next = queue.popLast() {
            guard seen.insert(next.key).inserted else { continue }
            result.append(next)
            queue += held[next.key] ?? []
        }
        return result
    }

    /// What to list under a row: running or waiting first, then the newest.
    public func children(of agent: AgentSummary) -> [AgentSummary] {
        members(of: agent).sorted { lhs, rhs in
            let left = ListArrangement.isLive(lhs), right = ListArrangement.isLive(rhs)
            return left != right ? left : lhs.updatedAt > rhs.updatedAt
        }
    }

    public func rollup(of agent: AgentSummary) -> Rollup? {
        let members = members(of: agent)
        guard !members.isEmpty else { return nil }
        return Rollup(count: members.count,
                      running: members.filter { $0.bucket == .running || $0.isRunning }.count,
                      needsInput: members.filter { $0.bucket == .needsInput }.count,
                      isWorkspace: members.contains { siblings.contains($0.key) })
    }
}

/// Provider-native identities are only meaningful within a parent conversation and its host.
public struct ProviderChildRef: Hashable, Sendable {
    public let parent: AgentRef
    public let childId: String

    public init(parent: AgentRef, childId: String) {
        self.parent = parent
        self.childId = childId
    }
}

public struct ProviderChild: Decodable, Hashable, Sendable, Identifiable {
    public let id: String
    public let parentAgentId: String
    public let parentSubagentId: String?
    public let provider: String
    public let title: String?
    public let description: String?
    public let subtitle: String?
    public let status: String
    public let updatedAt: String

    public var name: String {
        [title, description, subtitle].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "子任务"
    }

    public var statusLabel: String {
        switch status {
        case "running": "运行中"
        case "completed": "已完成"
        case "failed": "失败"
        case "canceled": "已取消"
        default: status
        }
    }
}

public struct ProviderChildren: Equatable, Sendable {
    public let children: [ProviderChild]
    public let loading: Bool
    public let error: String?
}

public struct ProviderChildPage: Decodable, Sendable {
    public let epoch: String
    public let reset: Bool
    public let start: String?
    public let end: String?
    public let hasOlder: Bool
    public let hasNewer: Bool
    public let rows: [TimelineRow]
}
