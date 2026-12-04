// Adapted from monocode-native/mobile/src/features/workspace/lastPlace.ts (MIT, Copyright (c) 2026 Nick and contributors).
import Foundation

/// The conversation the user last opened on a host, reopened at cold launch.
public struct LastPlace: Codable, Hashable, Sendable {
    public var agentId: String
    /// Seconds since 1970; the most recent place across hosts wins.
    public var savedAt: Double

    public init(agentId: String, savedAt: Double) { self.agentId = agentId; self.savedAt = savedAt }

    static func key(_ hostID: UUID) -> String { "paseo.lastPlace.\(hostID.uuidString)" }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }

    public static func decode(_ data: Data?) -> LastPlace? {
        guard let data, let place = try? JSONDecoder().decode(LastPlace.self, from: data),
              !place.agentId.isEmpty else { return nil }
        return place
    }

    /// The latest of several hosts' places.
    public static func winner(of places: [(hostID: UUID, place: LastPlace)]) -> (hostID: UUID, place: LastPlace)? {
        places.max { $0.place.savedAt < $1.place.savedAt }
    }

    /// Reopen only a conversation that is loaded and not archived.
    public func isOpenable(lookup: (String) -> (exists: Bool, archived: Bool)) -> Bool {
        let found = lookup(agentId)
        return found.exists && !found.archived
    }
}

/// UserDefaults persistence, one key per host. Writing the place already remembered does nothing.
public enum LastPlaceStore {
    /// The place last written (on any host), so revisiting it writes nothing. Per process, as Monocode's.
    nonisolated(unsafe) private static var written: AgentRef?

    public static func read(_ hostID: UUID, defaults: UserDefaults = .standard) -> LastPlace? {
        LastPlace.decode(defaults.data(forKey: LastPlace.key(hostID)))
    }

    public static func remember(_ ref: AgentRef, now: Date = .now, defaults: UserDefaults = .standard) {
        // Only the latest place across hosts is skipped: re-opening a host's old place after visiting
        // another host must refresh its time, or the other host would win at the next launch.
        guard written != ref else { return }
        written = ref
        defaults.set(LastPlace(agentId: ref.agentId, savedAt: now.timeIntervalSince1970).encoded(),
                     forKey: LastPlace.key(ref.hostID))
    }

    /// The most recently written place among these hosts.
    public static func latest(among hostIDs: [UUID], defaults: UserDefaults = .standard) -> (hostID: UUID, place: LastPlace)? {
        LastPlace.winner(of: hostIDs.compactMap { id in read(id, defaults: defaults).map { (id, $0) } })
    }
}
