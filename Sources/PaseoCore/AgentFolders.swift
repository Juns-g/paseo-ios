import Foundation

/// The value of the top-level `agent.metadata.monocodeFolder` key. The timestamp is Unix ms.
public struct AgentFolder: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let colorIndex: Int?
    public let customColor: String?
    public let updatedAt: Double

    public init?(id: String, name: String, colorIndex: Int? = nil, customColor: String? = nil, updatedAt: Double) {
        guard let name = Self.validName(name), !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id.utf16.count <= 128, updatedAt.isFinite,
              colorIndex.map({ (1...8).contains($0) }) ?? true,
              customColor.map(Self.isHexColor) ?? true else { return nil }
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
        self.customColor = customColor
        self.updatedAt = updatedAt
    }

    public static func validName(_ value: String) -> String? {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && name.utf16.count <= 80 ? name : nil
    }

    private static func isHexColor(_ value: String) -> Bool {
        value.utf8.count == 7 && value.utf8.first == 35 &&
            value.utf8.dropFirst().allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    private enum CodingKeys: String, CodingKey { case id, name, colorIndex, customColor, updatedAt }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let folder = try AgentFolder(id: fields.decode(String.self, forKey: .id),
                                           name: fields.decode(String.self, forKey: .name),
                                           colorIndex: fields.decodeIfPresent(Int.self, forKey: .colorIndex),
                                           customColor: fields.decodeIfPresent(String.self, forKey: .customColor),
                                           updatedAt: fields.decode(Double.self, forKey: .updatedAt)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid agent folder"))
        }
        self = folder
    }
}

/// Keep the rest of an agent and its page when a cached folder value is malformed.
@propertyWrapper
public struct DecodedAgentFolder: Codable, Hashable, Sendable {
    public var wrappedValue: AgentFolder?
    public init(wrappedValue: AgentFolder? = nil) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws { wrappedValue = try? AgentFolder(from: decoder) }
    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    func decode(_ type: DecodedAgentFolder.Type, forKey key: Key) throws -> DecodedAgentFolder {
        try decodeIfPresent(type, forKey: key) ?? DecodedAgentFolder()
    }
}

/// A daemon project ID, or an explicitly projectless workspace. An absent value on AgentSummary
/// means placement is unknown, for example in a cache from before this field existed.
public struct AgentFolderProject: Codable, Hashable, Sendable {
    public let projectKey: String?

    public init(projectKey: String?) { self.projectKey = projectKey }
}

public struct AgentFolderKey: Hashable, Sendable, Identifiable {
    public let hostID: UUID?
    public let project: AgentFolderProject
    public let folderID: String

    public init(hostID: UUID?, project: AgentFolderProject, folderID: String) {
        self.hostID = hostID
        self.project = project
        self.folderID = folderID
    }

    public var id: String {
        let scope = project.projectKey.map { "project:\($0.utf8.count):\($0)" } ?? "standalone"
        return HostScope.key("folder:\(scope):\(folderID)", on: hostID)
    }

    public func contains(_ agent: AgentSummary) -> Bool { agent.folderKey == self }
}

public struct AgentFolderGroup: Equatable, Sendable, Identifiable {
    public let key: AgentFolderKey
    public let folder: AgentFolder
    public let count: Int
    public var id: String { key.id }

    /// Choose across all loaded members in scope, including pinned and filtered-out sessions.
    /// When both timestamps tie, the lexicographically greatest agent ID wins.
    public static func resolve(_ agents: some Collection<AgentSummary>) -> [AgentFolderKey: Self] {
        var members: [AgentFolderKey: [String: AgentSummary]] = [:]
        for agent in agents {
            guard let key = agent.folderKey else { continue }
            if let old = members[key]?[agent.id], !precedes(old, agent) { continue }
            members[key, default: [:]][agent.id] = agent
        }
        return members.compactMapValues { agents in
            guard let winner = agents.values.max(by: precedes),
                  let key = winner.folderKey, let folder = winner.folder else { return nil }
            return Self(key: key, folder: folder, count: agents.count)
        }
    }

    private static func precedes(_ lhs: AgentSummary, _ rhs: AgentSummary) -> Bool {
        if lhs.folder?.updatedAt != rhs.folder?.updatedAt {
            return (lhs.folder?.updatedAt ?? 0) < (rhs.folder?.updatedAt ?? 0)
        }
        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
        return lhs.id.utf8.lexicographicallyPrecedes(rhs.id.utf8)
    }

    static func targets(for key: AgentFolderKey, in agents: [AgentSummary]) -> [String] {
        Set(agents.lazy.filter(key.contains).map(\.id)).sorted()
    }
}

public extension AgentSummary {
    var folderKey: AgentFolderKey? {
        guard let folderProject, let folder else { return nil }
        return AgentFolderKey(hostID: hostID, project: folderProject, folderID: folder.id)
    }
}

public enum AgentFolderDestination: Sendable {
    case existing(AgentFolderKey)
    case new(String)
    case loose
}

public enum AgentFolderEdit: Sendable {
    case rename(String)
    /// A palette index, or nil for the default wash.
    case color(Int?)
    case disband
}

struct AgentFolderInventory: Decodable, Sendable {
    let generation: Int
    let agents: [AgentSummary]
}

public struct AgentFolderWriteFailure: LocalizedError, Sendable, Identifiable {
    public struct Entry: Decodable, Sendable, Identifiable {
        public let id: String
        public let error: String
    }

    public let id = UUID()
    public let confirmedCount: Int
    public let failed: [Entry]
    public let refreshFailed: [Entry]
    public var errorDescription: String? { "部分文件夹更新需要检查" }
}

struct AgentFolderWriteResult: Decodable, Sendable {

    let succeeded: [String]
    let failed: [AgentFolderWriteFailure.Entry]
    let refreshFailed: [AgentFolderWriteFailure.Entry]

    func check() throws {
        if !failed.isEmpty || !refreshFailed.isEmpty {
            throw AgentFolderWriteFailure(confirmedCount: succeeded.count, failed: failed, refreshFailed: refreshFailed)
        }
    }
}

enum AgentFolderAccess {
    static func canWrite(supported: Bool, writable: Bool, connected: Bool) -> Bool {
        supported && writable && connected
    }
}

/// Built only while browsing folders. Include pinned and folded sessions regardless of how
/// the conversation list is grouped, but never surface a locally hidden conversation.
package struct AgentFolderIndex {
    package let conversations: [AgentSummary]
    package let groups: [AgentFolderGroup]
    package let members: [AgentFolderKey: [AgentSummary]]

    package init(agents: [AgentSummary], host: UUID?, hidden: (agents: Set<String>, projects: Set<String>)) {
        var seen = Set<String>()
        let visible = agents.filter { agent in
            agent.folderProject != nil && (host == nil || agent.hostID == host) &&
                !hidden.agents.contains(agent.key) && !hidden.projects.contains(agent.scopedProjectKey) &&
                seen.insert(agent.key).inserted
        }.sorted { $0.updatedAt == $1.updatedAt ? $0.key < $1.key : $0.updatedAt > $1.updatedAt }
        conversations = visible
        groups = AgentFolderGroup.resolve(visible).values.sorted {
            let order = $0.folder.name.localizedStandardCompare($1.folder.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        var byFolder: [AgentFolderKey: [AgentSummary]] = [:]
        for agent in visible {
            if let key = agent.folderKey { byFolder[key, default: []].append(agent) }
        }
        members = byFolder
    }

    package func candidates(for group: AgentFolderGroup?) -> [AgentSummary] {
        conversations.filter { agent in
            guard !agent.isArchived, agent.folderKey == nil else { return false }
            guard let group else { return true }
            return agent.hostID == group.key.hostID && agent.folderProject == group.key.project
        }
    }
}
