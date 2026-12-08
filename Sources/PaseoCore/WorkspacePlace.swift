import Foundation

/// Where the file and terminal tabs work: one directory on one host, plus a Paseo workspace there
/// (terminals belong to one). Identity is the host plus the directory: on a typical host every
/// conversation has its own workspace in the same checkout, so keying by workspace listed one entry per
/// conversation. The workspace id and activity only ride along.
public struct WorkspacePlace: Hashable, Sendable, Identifiable {
    public var hostID: UUID
    public var cwd: String
    public var workspaceId: String?
    /// The directory's own name ("example-workspace"), shown in the workspace menu.
    public var title: String
    public var projectName: String
    public var branch: String?
    /// The newest activity of a conversation there (ms), for ordering.
    public var activity: Double

    public init(hostID: UUID, cwd: String, workspaceId: String?, projectName: String,
                branch: String? = nil, activity: Double = 0) {
        self.hostID = hostID
        self.cwd = Self.normalized(cwd)
        self.workspaceId = workspaceId
        self.title = Self.folderName(self.cwd)
        self.projectName = projectName
        self.branch = branch
        self.activity = activity
    }

    /// A conversation's place: its directory and workspace on its host.
    public init(agent: AgentSummary, hostID: UUID) {
        self.init(hostID: hostID, cwd: agent.cwd, workspaceId: agent.workspaceId, projectName: agent.projectName,
                  branch: agent.branch, activity: Self.activity(of: agent))
    }

    public var id: String { "\(hostID.uuidString)|\(cwd)" }

    /// Same host and directory, whichever conversation (workspace) it came from.
    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// "/Users/me/code/example-workspace/" → "/Users/me/code/example-workspace".
    static func normalized(_ path: String) -> String {
        var path = path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }

    static func folderName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The directories of a host's live conversations, most recently active first, one per directory.
    /// Each carries the workspace (and branch) of its most recently active conversation, which new
    /// terminals join. Archived conversations are skipped; sub-agents count toward their directory.
    public static func recent(_ agents: some Sequence<AgentSummary>, hostID: UUID, limit: Int = 40) -> [WorkspacePlace] {
        var byKey: [String: WorkspacePlace] = [:]
        for agent in agents where !agent.isArchived && !agent.cwd.isEmpty {
            let place = WorkspacePlace(agent: agent, hostID: hostID)
            if let existing = byKey[place.id], existing.activity >= place.activity { continue }
            byKey[place.id] = place
        }
        let sorted = byKey.values.sorted { a, b in
            a.activity != b.activity ? a.activity > b.activity : a.id < b.id
        }
        return Array(sorted.prefix(limit))
    }

    static func activity(of agent: AgentSummary) -> Double {
        max(agent.updatedAt, agent.lastUserMessageAt ?? 0)
    }
}

// MARK: - Host overview (the `host-overview` plugin's `host.overview`)

/// A host's machine stats, from the daemon's `host-overview` plugin (when it has one).
public struct HostOverview: Codable, Sendable, Equatable {
    public struct Host: Codable, Sendable, Equatable {
        public var hostname: String
        public var platform: String
        public var osRelease: String
        public var osVersion: String
        public var arch: String
        public var machine: String
        public var uptimeSeconds: Double
    }

    public struct CPU: Codable, Sendable, Equatable {
        public var model: String
        public var cores: Int
        public var usagePercent: Double
        public var loadAverage: [Double]
    }

    public struct Memory: Codable, Sendable, Equatable {
        public var totalBytes: Double
        public var usedBytes: Double
        public var availableBytes: Double
    }

    public struct Disk: Codable, Sendable, Equatable {
        public var role: String
        public var path: String
        public var totalBytes: Double
        public var availableBytes: Double
        public var usedBytes: Double
    }

    public struct Versions: Codable, Sendable, Equatable {
        public var daemon: String?
        public var node: String
    }

    public struct Provider: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var label: String
        public var status: String
        public var enabled: Bool
    }

    public var sampledAt: String
    public var host: Host
    public var cpu: CPU
    public var memory: Memory
    public var disks: [Disk]
    public var versions: Versions
    public var providers: [Provider]

    /// Used share of a total, 0…1.
    public static func fraction(_ used: Double, of total: Double) -> Double {
        total > 0 ? min(max(used / total, 0), 1) : 0
    }

    /// "3天4小时" / "4小时12分" / "12分".
    public static func uptime(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        let days = total / 86_400, hours = total % 86_400 / 3_600, minutes = total % 3_600 / 60
        if days > 0 { return "\(days)天\(hours)小时" }
        if hours > 0 { return "\(hours)小时\(minutes)分" }
        return "\(minutes)分"
    }
}
