import Foundation

/// Relationships among the globally visible conversations, independent of the list's current scope.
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

        /// The total and the most urgent state shown on a list row.
        public var compactText: String {
            if needsInput > 0 { return "\(count) · \(needsInput) 待处理" }
            if running > 0 { return "\(count) · \(running) 运行中" }
            return "\(count)"
        }
    }

    private struct Activity: Sendable {
        var updatedAt: Double
        var rollup = Rollup()
    }

    private var parents: [String: String] = [:]
    private var holders: [String: String] = [:]
    private var held: [String: [AgentSummary]] = [:]
    private var siblings: Set<String> = []
    private var agents: [String: AgentSummary] = [:]
    private var leads: [String: AgentSummary] = [:]
    private var activity: [String: Activity] = [:]
    private let serverIDs: [UUID: String]
    private let hostsByServer: [String: [UUID]]

    /// Archived members can be named in a search or archive list. Only live members hold rows.
    public init(_ agents: some Collection<AgentSummary>, foldsWorkspaces: Bool = false, respectsFolders: Bool = false,
                serverIDs: [UUID: String] = [:]) {
        self.serverIDs = serverIDs
        hostsByServer = Dictionary(grouping: serverIDs.keys.sorted { $0.uuidString < $1.uuidString }) { serverIDs[$0]! }
        for agent in agents where !agent.isArchived {
            self.agents[agent.key] = agent
        }
        for agent in self.agents.values where agent.isSubAgent {
            if let parent = explicitParent(of: agent) { parents[agent.key] = parent.key }
        }
        removeCycles()
        holders = parents

        if foldsWorkspaces {
            for agent in agents {
                guard let pin = agent.pinKey else { continue }
                if let lead = leads[pin], !Self.outranks(agent, lead) { continue }
                leads[pin] = agent
            }
            for agent in self.agents.values where !agent.isSubAgent {
                guard let lead = workspaceLead(of: agent), !lead.isSubAgent,
                      !respectsFolders || agent.folderKey == nil || agent.folderKey == lead.folderKey else { continue }
                holders[agent.key] = lead.key
                siblings.insert(agent.key)
            }
        }
        for (member, holder) in holders {
            held[holder, default: []].append(self.agents[member]!)
        }
        summarizeActivity()
    }

    private static func outranks(_ lhs: AgentSummary, _ rhs: AgentSummary) -> Bool {
        if lhs.isArchived != rhs.isArchived { return !lhs.isArchived }
        if lhs.isSubAgent != rhs.isSubAgent { return !lhs.isSubAgent }
        let left = lhs.createdAt > 0 ? lhs.createdAt : .infinity
        let right = rhs.createdAt > 0 ? rhs.createdAt : .infinity
        return left == right ? lhs.key < rhs.key : left < right
    }

    private func explicitParent(of agent: AgentSummary) -> AgentSummary? {
        guard agent.isSubAgent, let id = agent.parentAgentId else { return nil }
        if let server = agent.parentServerId, !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           server != agent.hostID.flatMap({ serverIDs[$0] }) {
            return hostsByServer[server]?.lazy.compactMap { agents[HostScope.key(id, on: $0)] }.first
        }
        return agents[HostScope.key(id, on: agent.hostID)]
    }

    private mutating func removeCycles() {
        var checked = Set<String>()
        for start in agents.keys where !checked.contains(start) {
            var path = Set<String>()
            var current = start
            while !checked.contains(current), let parent = parents[current] {
                if !path.insert(current).inserted {
                    repeat {
                        current = parents.removeValue(forKey: current)!
                    } while parents[current] != nil
                    break
                }
                current = parent
            }
            checked.formUnion(path)
        }
    }

    /// The child's parent while it is loaded and unarchived.
    public func parent(of agent: AgentSummary) -> AgentSummary? {
        if agents[agent.key] != nil { return parents[agent.key].flatMap { agents[$0] } }
        return explicitParent(of: agent).flatMap { $0.key == agent.key ? nil : $0 }
    }

    private func workspaceLead(of agent: AgentSummary) -> AgentSummary? {
        agent.pinKey.flatMap { leads[$0] }.flatMap { $0.key == agent.key ? nil : $0 }
    }

    public func title(of agent: AgentSummary) -> String {
        workspaceLead(of: agent) == nil ? agent.displayTitle : agent.ownTitle
    }

    package func memberHint(of agent: AgentSummary) -> String? {
        if agent.isSubAgent {
            return parent(of: agent).map { "↳ \(title(of: $0))" } ?? "子任务"
        }
        guard let lead = workspaceLead(of: agent) else { return nil }
        if lead.isSubAgent || (agent.folderKey != nil && agent.folderKey != lead.folderKey) { return "同工作区" }
        return "↳ \(title(of: lead))"
    }

    /// The row an agent folds under: its parent, or its workspace's lead. Nil for a row of its own.
    public func holder(of agent: AgentSummary) -> AgentSummary? {
        holders[agent.key].flatMap { agents[$0] }
    }

    enum Placement { case main, folded, external }

    func placement(of agent: AgentSummary, isInScope: (AgentSummary) -> Bool) -> Placement {
        let holder = holder(of: agent)
        guard agent.isSubAgent else { return holder == nil ? .main : .folded }
        guard let holder, isInScope(holder) else { return .external }
        // An implicit member under an out-of-scope anchor has no row in this scope.
        if siblings.contains(holder.key), let anchor = self.holder(of: holder), !isInScope(anchor) { return .external }
        return .folded
    }

    /// What to list under a row, including descendants: running or waiting first, then the newest.
    public func children(of agent: AgentSummary) -> [AgentSummary] {
        var result: [AgentSummary] = []
        var queue = held[agent.key] ?? []
        while let next = queue.popLast() {
            result.append(next)
            queue += held[next.key] ?? []
        }
        return result.sorted { lhs, rhs in
            let left = ListArrangement.isLive(lhs), right = ListArrangement.isLive(rhs)
            if left != right { return left }
            return lhs.updatedAt == rhs.updatedAt ? lhs.key < rhs.key : lhs.updatedAt > rhs.updatedAt
        }
    }

    public func rollup(of agent: AgentSummary) -> Rollup? {
        activity[agent.key]?.rollup
    }

    func updatedAt(of agent: AgentSummary) -> Double {
        activity[agent.key]?.updatedAt ?? agent.updatedAt
    }

    private mutating func summarizeActivity() {
        var pending = held.mapValues(\.count)
        var ready = agents.keys.filter { pending[$0] == nil }
        while let key = ready.popLast() {
            guard let child = agents[key], let holder = holders[key], let parent = agents[holder] else { continue }
            let nested = activity[key]
            var combined = activity[holder] ?? Activity(updatedAt: parent.updatedAt)
            combined.updatedAt = max(combined.updatedAt, nested?.updatedAt ?? child.updatedAt)
            combined.rollup.count += 1 + (nested?.rollup.count ?? 0)
            if child.bucket == .needsInput { combined.rollup.needsInput += 1 }
            else if child.bucket == .running || child.isRunning { combined.rollup.running += 1 }
            combined.rollup.running += nested?.rollup.running ?? 0
            combined.rollup.needsInput += nested?.rollup.needsInput ?? 0
            combined.rollup.isWorkspace = combined.rollup.isWorkspace || siblings.contains(key) || nested?.rollup.isWorkspace == true
            activity[holder] = combined
            pending[holder, default: 0] -= 1
            if pending[holder] == 0 { ready.append(holder) }
        }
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
