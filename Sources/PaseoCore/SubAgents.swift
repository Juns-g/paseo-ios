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
public struct SubAgentFamily: Sendable {
    /// What a parent row says about its children.
    public struct Rollup: Equatable, Sendable {
        public var count = 0
        public var running = 0
        public var needsInput = 0

        public init(count: Int = 0, running: Int = 0, needsInput: Int = 0) {
            self.count = count
            self.running = running
            self.needsInput = needsInput
        }

        /// "13 个子任务", "子任务 2 运行中", or "子任务 1 待处理" (waiting outranks working).
        public var text: String {
            if needsInput > 0 { return "子任务 \(needsInput) 待处理" }
            if running > 0 { return "子任务 \(running) 运行中" }
            return "\(count) 个子任务"
        }

        /// What a list row shows after its symbol: "13", "2 运行中" or "1 待处理".
        public var compactText: String {
            if needsInput > 0 { return "\(needsInput) 待处理" }
            if running > 0 { return "\(running) 运行中" }
            return "\(count)"
        }
    }

    /// Parent key → its loaded, unarchived children, keyed across hosts (`AgentSummary.key`).
    private var children: [String: [AgentSummary]] = [:]
    private var agents: [String: AgentSummary] = [:]

    /// `agents` are every host's loaded, unarchived conversations.
    public init(_ agents: some Collection<AgentSummary>) {
        for agent in agents where !agent.isArchived {
            self.agents[agent.key] = agent
        }
        for agent in self.agents.values {
            guard let parent = Self.parentKey(of: agent), parent != agent.key, self.agents[parent] != nil else { continue }
            children[parent, default: []].append(agent)
        }
    }

    public static func parentKey(of agent: AgentSummary) -> String? {
        agent.parentAgentId.map { HostScope.key($0, on: agent.hostID) }
    }

    /// The child's parent while it is loaded and unarchived.
    public func parent(of agent: AgentSummary) -> AgentSummary? {
        Self.parentKey(of: agent).flatMap { agents[$0] }.flatMap { $0.key == agent.key ? nil : $0 }
    }

    /// Children to list under a parent: running or waiting first, then the newest.
    public func children(of agent: AgentSummary) -> [AgentSummary] {
        (children[agent.key] ?? []).sorted { lhs, rhs in
            let left = ListArrangement.isLive(lhs), right = ListArrangement.isLive(rhs)
            return left != right ? left : lhs.updatedAt > rhs.updatedAt
        }
    }

    public func rollup(of agent: AgentSummary) -> Rollup? {
        guard let members = children[agent.key], !members.isEmpty else { return nil }
        return Rollup(count: members.count,
                      running: members.filter { $0.bucket == .running || $0.isRunning }.count,
                      needsInput: members.filter { $0.bucket == .needsInput }.count)
    }
}
