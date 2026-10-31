// Adapted from the Paseo fork of Monocode (24630f8f, host-adapter.mjs `seen` / clearAttention;
// MIT, Copyright (c) 2026 Nick and contributors).
import Foundation

/// Finished or failed conversations the user opened here. They read as seen right away, even while
/// the daemon's clear is slow or lost; Paseo's own state is never written by this. An episode is
/// keyed by the agent's `updatedAt`, which holds while idle and moves on with a newer finish.
public struct SeenAttention: Codable, Equatable, Sendable {
    public private(set) var viewed: [String: Double] = [:]

    public init() {}

    /// Records the open; false when there is nothing to mark (or a permission keeps its attention).
    @discardableResult
    public mutating func view(_ agent: AgentSummary) -> Bool {
        guard Self.clearable(agent), viewed[agent.id] != agent.updatedAt else { return false }
        viewed[agent.id] = agent.updatedAt
        return true
    }

    /// The agent as the list shows it.
    public func apply(_ agent: AgentSummary) -> AgentSummary {
        guard Self.clearable(agent), let at = viewed[agent.id], agent.updatedAt <= at else { return agent }
        var seen = agent
        seen.attentionReason = nil
        if seen.bucket == .attention { seen.bucket = .done }
        return seen
    }

    /// Forgets episodes the daemon no longer reports (cleared, resumed, newer); true when it changed.
    @discardableResult
    public mutating func prune(_ incoming: AgentSummary) -> Bool {
        guard let at = viewed[incoming.id] else { return false }
        guard !Self.clearable(incoming) || incoming.updatedAt > at else { return false }
        viewed[incoming.id] = nil
        return true
    }

    /// After a full list: only agents still on it are kept.
    @discardableResult
    public mutating func keep(_ ids: Set<String>) -> Bool {
        let before = viewed.count
        viewed = viewed.filter { ids.contains($0.key) }
        return viewed.count != before
    }

    private static func clearable(_ agent: AgentSummary) -> Bool {
        agent.isUnread && agent.attentionReason != "permission" && agent.pendingPermissions.isEmpty
    }

    // MARK: Storage

    static func load(for hostID: UUID) -> SeenAttention {
        guard let data = UserDefaults.standard.data(forKey: key(hostID)),
              let seen = try? JSONDecoder().decode(SeenAttention.self, from: data) else { return SeenAttention() }
        return seen
    }

    func save(for hostID: UUID) {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(hostID))
    }

    static func remove(for hostID: UUID) {
        UserDefaults.standard.removeObject(forKey: key(hostID))
    }

    private static func key(_ hostID: UUID) -> String { "paseo.seen.\(hostID.uuidString)" }
}
