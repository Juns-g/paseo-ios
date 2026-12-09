import Foundation
import Security

public struct HostConfig: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// `host:port` or a ws(s):// URL on the LAN.
        case direct
        /// A `relay://…` or `https://app.paseo.sh/#…` pairing link (end-to-end encrypted).
        case pairing
    }

    public var id: UUID
    public var name: String
    /// Ways to reach this daemon (LAN, relay), as the official app's `HostProfile.connections`.
    /// Never empty. Each route's target lives in the Keychain under the route's id.
    public var routes: [HostRoute]
    /// The daemon's identity, learned on the first connect; a second route to the same daemon joins this host.
    public var serverId: String?
    /// Enabled hosts all stay connected; their conversations share one list.
    public var isEnabled: Bool
    /// A route the user fixed (设置 › 主机 › 线路). Nil is 自动: race all routes, LAN preferred.
    public var pinnedRouteID: UUID?
    /// Saved before multi-host (no flag on disk); `AppStore` decides once which of these stay on.
    var isLegacy = false

    /// One route whose id is the host's own, so a target saved before routes keeps its Keychain item.
    public init(id: UUID, name: String, kind: Kind, isEnabled: Bool = true) {
        self.init(id: id, name: name, routes: [HostRoute(id: id, kind: kind)], isEnabled: isEnabled)
    }

    public init(id: UUID, name: String, routes: [HostRoute], serverId: String? = nil, isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.routes = routes
        self.serverId = serverId
        self.isEnabled = isEnabled
    }

    /// The first route's kind (older builds read only this).
    public var kind: Kind { routes.first?.kind ?? .direct }

    private enum CodingKeys: String, CodingKey { case id, name, kind, routes, serverId, isEnabled, pinnedRouteID }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        // Saved before routes: its single target (Keychain account = host id) becomes route 1.
        let kind = try container.decode(Kind.self, forKey: .kind)
        let routes = try container.decodeIfPresent([HostRoute].self, forKey: .routes) ?? []
        self.routes = routes.isEmpty ? [HostRoute(id: id, kind: kind)] : routes
        serverId = try container.decodeIfPresent(String.self, forKey: .serverId)
        let flag = try container.decodeIfPresent(Bool.self, forKey: .isEnabled)
        isEnabled = flag ?? true
        isLegacy = flag == nil
        pinnedRouteID = try container.decodeIfPresent(UUID.self, forKey: .pinnedRouteID)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(kind, forKey: .kind)
        try container.encode(routes, forKey: .routes)
        try container.encodeIfPresent(serverId, forKey: .serverId)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encodeIfPresent(pinnedRouteID, forKey: .pinnedRouteID)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.routes == rhs.routes && lhs.serverId == rhs.serverId
            && lhs.isEnabled == rhs.isEnabled && lhs.pinnedRouteID == rhs.pinnedRouteID
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Classifies pasted input the same way the SDK's `parseHostTarget` routes it.
    public static func kind(of input: String) -> Kind {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("relay://") || text.contains("#offer=") || text.contains("#connect=") ? .pairing : .direct
    }
}

/// Host metadata lives in UserDefaults; each route's connection target (which may be a
/// pairing secret or carry a password) lives only in the Keychain, keyed by the route's id.
/// With iCloud sync on (`CloudSync`), targets are synchronizable items, so the user's other devices get them.
public struct HostStore: @unchecked Sendable {
    /// iCloud sync on or off (default on); never synced itself.
    public static let cloudSyncKey = "paseo.cloudSync"
    /// Posted (object: the defaults) whenever the host list is saved.
    public static let didChangeHosts = Notification.Name("PaseoHostStoreDidChangeHosts")
    private static let hostsKey = "paseo.hosts"
    private static let activeKey = "paseo.activeHost"
    private static let clientIdKey = "paseo.clientId"
    /// Keychain items are already scoped to the app's own access group; the service name only follows
    /// the bundle id so it reads right in a fork (and stays what existing installs saved under).
    private static let service = AppIdentity.scoped("host-target")
    private let defaults: UserDefaults

    /// Tests pass their own suite; the app uses the standard defaults.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var hosts: [HostConfig] {
        get {
            guard let data = defaults.data(forKey: Self.hostsKey) else { return [] }
            return (try? JSONDecoder().decode([HostConfig].self, from: data)) ?? []
        }
        nonmutating set {
            defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.hostsKey)
            NotificationCenter.default.post(name: Self.didChangeHosts, object: defaults)
        }
    }

    public var activeHostID: UUID? {
        get { defaults.string(forKey: Self.activeKey).flatMap(UUID.init) }
        nonmutating set { defaults.set(newValue?.uuidString, forKey: Self.activeKey) }
    }

    /// A stable per-install client id, as the official app keeps one.
    public var clientId: String {
        if let id = defaults.string(forKey: Self.clientIdKey) { return id }
        let id = "paseo-ios-\(UUID().uuidString.lowercased())"
        defaults.set(id, forKey: Self.clientIdKey)
        return id
    }

    /// The host's routes that still have a target, in the order they are tried (LAN first).
    public func routeTargets(for host: HostConfig) -> [(route: HostRoute, target: String)] {
        RoutePlan.ordered(host.routes).compactMap { route in target(for: route.id).map { (route, $0) } }
    }

    public func target(for id: UUID) -> String? {
        read(id, synchronizable: kSecAttrSynchronizableAny)
    }

    /// Whether new targets go to iCloud Keychain.
    var synchronizes: Bool { defaults.object(forKey: Self.cloudSyncKey) as? Bool ?? true }

    public func setTarget(_ target: String, for id: UUID) throws {
        removeTarget(for: id)
        var status = add(target, for: id, synchronizable: synchronizes)
        // A build without the keychain entitlement: keep the target on this device.
        if status == errSecMissingEntitlement { status = add(target, for: id, synchronizable: false) }
        guard status == errSecSuccess else { throw BridgeError.runtime("无法保存到钥匙串（\(status)）") }
    }

    /// Sync on: removes the target everywhere (the host is gone on every device). Off: only this device's copy.
    public func removeTarget(for id: UUID) {
        SecItemDelete(baseQuery(id, synchronizable: synchronizes ? kSecAttrSynchronizableAny : kCFBooleanFalse!) as CFDictionary)
    }

    /// Turning sync on moves this device's targets into iCloud Keychain; turning it off keeps a
    /// device-only copy of each (the iCloud one stays, the other devices still use it).
    public func migrateTargets(synchronizable: Bool, routeIDs: [UUID]) {
        for id in routeIDs {
            let local = read(id, synchronizable: kCFBooleanFalse!), synced = read(id, synchronizable: kCFBooleanTrue!)
            if synchronizable, let local {
                if synced != nil || add(local, for: id, synchronizable: true) == errSecSuccess {
                    SecItemDelete(baseQuery(id, synchronizable: kCFBooleanFalse!) as CFDictionary)
                }
            } else if !synchronizable, local == nil, let synced {
                add(synced, for: id, synchronizable: false)
            }
        }
    }

    private func read(_ id: UUID, synchronizable: Any) -> String? {
        var query = baseQuery(id, synchronizable: synchronizable)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    private func add(_ target: String, for id: UUID, synchronizable: Bool) -> OSStatus {
        var item = baseQuery(id, synchronizable: synchronizable ? kCFBooleanTrue! : kCFBooleanFalse!)
        item[kSecValueData as String] = Data(target.utf8)
        // Synchronizable items can't be ThisDeviceOnly.
        item[kSecAttrAccessible as String] = synchronizable ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    private func baseQuery(_ id: UUID, synchronizable: Any) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: id.uuidString,
            kSecAttrSynchronizable as String: synchronizable,
        ]
    }
}
