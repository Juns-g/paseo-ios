import Foundation

/// One conversation on one host. Agent ids come from each daemon, so the host travels with them.
public struct AgentRef: Hashable, Codable, Sendable {
    public var hostID: UUID
    public var agentId: String

    public init(hostID: UUID, agentId: String) {
        self.hostID = hostID
        self.agentId = agentId
    }
}

/// Keys that are only unique per daemon (agent ids, project paths, workspace ids) made unique
/// across hosts. Without a host (tests, single-host data) the key is unchanged.
public enum HostScope {
    public static func key(_ key: String, on hostID: UUID?) -> String {
        hostID.map { "\($0.uuidString)|\(key)" } ?? key
    }
}

/// Short labels for the host badge on list rows: "Mac mini" → "mini", "Laptop" → "Laptop".
/// The last word is usually what tells hosts apart; when two would collide, the full name is used.
public enum HostBadges {
    public static let maximumLength = 8

    public static func labels(for hosts: [(id: UUID, name: String)]) -> [UUID: String] {
        func short(_ name: String) -> String {
            let words = name.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).map(String.init)
            let last = words.last ?? name
            let pick = last.count >= 2 ? last : name
            return String(pick.prefix(maximumLength))
        }
        var labels: [UUID: String] = [:]
        let shorts = hosts.map { short($0.name) }
        for (index, host) in hosts.enumerated() {
            let collides = shorts.enumerated().contains { $0.offset != index && $0.element == shorts[index] }
            labels[host.id] = collides ? String(host.name.prefix(maximumLength * 2)) : shorts[index]
        }
        return labels
    }
}
