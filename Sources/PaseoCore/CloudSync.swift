import Foundation
import Observation

// iCloud sync between the user's own devices (same Apple ID): host metadata and a few settings go
// through `NSUbiquitousKeyValueStore`; each route's target (pairing link, address, password) goes
// through iCloud Keychain (`HostStore`, synchronizable items). Device identity never syncs: the
// clientId, the default host, last place, hidden lists and caches stay on each device.

/// One host as it is shared through iCloud: metadata only, no target. A tombstone keeps a deletion.
public struct SyncedHost: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var routes: [HostRoute]
    public var serverId: String?
    public var isEnabled: Bool
    public var pinnedRouteID: UUID?
    /// Position in the host list.
    public var order: Int
    /// When this record last changed on any device (the newer one wins).
    public var modifiedAt: Date
    public var isDeleted: Bool

    public init(_ host: HostConfig, order: Int, modifiedAt: Date) {
        id = host.id
        name = host.name
        routes = host.routes
        serverId = host.serverId
        isEnabled = host.isEnabled
        pinnedRouteID = host.pinnedRouteID
        self.order = order
        self.modifiedAt = modifiedAt
        isDeleted = false
    }

    public static func tombstone(_ id: UUID, at date: Date) -> SyncedHost {
        var record = SyncedHost(HostConfig(id: id, name: "", kind: .direct), order: 0, modifiedAt: date)
        record.routes = []
        record.isDeleted = true
        return record
    }

    public var host: HostConfig {
        var host = HostConfig(id: id, name: name, routes: routes, serverId: serverId, isEnabled: isEnabled)
        host.pinnedRouteID = pinnedRouteID
        return host
    }

    /// Same content, whatever the time.
    func sameContent(as other: SyncedHost) -> Bool {
        var other = other
        other.modifiedAt = modifiedAt
        return self == other
    }
}

/// A synced setting's value (the plist types `@AppStorage` writes). Nil in `SyncedSetting` is "reset".
public enum SettingValue: Codable, Equatable, Sendable {
    case bool(Bool), double(Double), string(String), data(Data)

    init?(_ object: Any?) {
        switch object {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): self = .bool(number.boolValue)
        case let number as NSNumber: self = .double(number.doubleValue)
        case let string as String: self = .string(string)
        case let data as Data: self = .data(data)
        default: return nil
        }
    }

    var object: Any {
        switch self {
        case .bool(let value): value
        case .double(let value): value
        case .string(let value): value
        case .data(let value): value
        }
    }
}

public struct SyncedSetting: Codable, Equatable, Sendable {
    public var value: SettingValue?
    public var modifiedAt: Date

    public init(value: SettingValue?, modifiedAt: Date) {
        self.value = value
        self.modifiedAt = modifiedAt
    }
}

public enum SyncMerge {
    /// Records seeded from what was already on a device before its first sync carry this time, so
    /// anything the cloud already has wins over them (ties go to the remote side).
    public static let seedDate = Date(timeIntervalSince1970: 0)
    /// Tombstones older than this are dropped.
    public static let tombstoneLifetime: TimeInterval = 90 * 24 * 3600

    /// Per host id the newer record wins (a tie: the tombstone, else the remote one). Then two live
    /// hosts for the same daemon (`serverId`, added separately on two devices) become one: the smaller
    /// id stays, the other turns into a tombstone, the same choice on every device.
    public static func hosts(local: [SyncedHost], remote: [SyncedHost], now: Date) -> [SyncedHost] {
        var byID: [UUID: SyncedHost] = [:]
        for record in local { byID[record.id] = record }
        for record in remote {
            guard let mine = byID[record.id] else { byID[record.id] = record; continue }
            if record.modifiedAt > mine.modifiedAt
                || (record.modifiedAt == mine.modifiedAt && (record.isDeleted || !mine.isDeleted)) {
                byID[record.id] = record
            }
        }
        var byServer: [String: UUID] = [:]
        for record in byID.values.sorted(by: { $0.id.uuidString < $1.id.uuidString }) where !record.isDeleted {
            guard let serverId = record.serverId else { continue }
            if let keeper = byServer[serverId] {
                let time = max(record.modifiedAt, byID[keeper]!.modifiedAt)
                byID[record.id] = .tombstone(record.id, at: time)
            } else {
                byServer[serverId] = record.id
            }
        }
        // Live hosts are renumbered 0, 1, 2… (the same on every device), so the list read back matches.
        var position = 0
        return byID.values
            .filter { !$0.isDeleted || now.timeIntervalSince($0.modifiedAt) < tombstoneLifetime }
            .sorted { ($0.isDeleted ? 1 : 0, $0.order, $0.id.uuidString) < ($1.isDeleted ? 1 : 0, $1.order, $1.id.uuidString) }
            .map { record in
                guard !record.isDeleted else { return record }
                var record = record
                record.order = position
                position += 1
                return record
            }
    }

    /// The live hosts in list order.
    public static func liveHosts(_ records: [SyncedHost]) -> [HostConfig] {
        records.filter { !$0.isDeleted }
            .sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
            .map(\.host)
    }

    /// The local records after the host list changed: changed hosts get `now`, removed ones a tombstone.
    /// Without a ledger (first sync on this device) everything is seeded with `seedDate`.
    public static func ledger(_ previous: [SyncedHost]?, hosts: [HostConfig], now: Date) -> [SyncedHost] {
        let old = Dictionary((previous ?? []).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        let time = previous == nil ? seedDate : now
        var records = hosts.enumerated().map { index, host in
            let record = SyncedHost(host, order: index, modifiedAt: time)
            if let before = old[host.id], !before.isDeleted, before.sameContent(as: record) { return before }
            return record
        }
        let current = Set(hosts.map(\.id))
        for record in previous ?? [] where !current.contains(record.id) {
            records.append(record.isDeleted ? record : .tombstone(record.id, at: now))
        }
        return records
    }

    /// Per key the newer value wins (a tie: the remote one).
    public static func settings(local: [String: SyncedSetting], remote: [String: SyncedSetting]) -> [String: SyncedSetting] {
        local.merging(remote) { mine, theirs in theirs.modifiedAt >= mine.modifiedAt ? theirs : mine }
    }

    /// The local settings records after a change. A key never set (and never synced) gets no record,
    /// so a fresh device's defaults never override the cloud's choices.
    public static func settingsLedger(_ previous: [String: SyncedSetting]?, values: [String: SettingValue],
                                      keys: [String], now: Date) -> [String: SyncedSetting] {
        var records = previous ?? [:]
        let time = previous == nil ? seedDate : now
        for key in keys {
            let value = values[key]
            if let before = records[key] {
                if before.value != value { records[key] = SyncedSetting(value: value, modifiedAt: time) }
            } else if let value {
                records[key] = SyncedSetting(value: value, modifiedAt: time)
            }
        }
        return records
    }
}

/// The part of `NSUbiquitousKeyValueStore` sync uses (tests pass a dictionary).
public protocol CloudKeyValueStore: AnyObject {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    @discardableResult func synchronize() -> Bool
}

extension NSUbiquitousKeyValueStore: CloudKeyValueStore {}

/// Keeps this device's hosts and chosen settings in step with iCloud. Off: nothing is read from or
/// written to iCloud, and local data stays as it is (local changes are still tracked, so turning it
/// back on later merges them by time).
@Observable @MainActor
public final class CloudSync {
    public static let enabledKey = HostStore.cloudSyncKey
    static let hostsKey = "hosts.v1"
    static let settingsKey = "settings.v1"
    private static let hostLedgerKey = "paseo.sync.hosts"
    private static let settingsLedgerKey = "paseo.sync.settings"
    private static let lastSyncKey = "paseo.sync.last"

    public private(set) var lastSyncedAt: Date?
    public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            hostStore.migrateTargets(synchronizable: isEnabled, routeIDs: hostStore.hosts.flatMap { $0.routes.map(\.id) })
            if isEnabled { syncNow() }
        }
    }

    /// Hosts that came from iCloud, for `AppStore.adoptSyncedHosts`.
    @ObservationIgnored public var onHostsChanged: (([HostConfig]) -> Void)?

    @ObservationIgnored private let cloud: CloudKeyValueStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let hostStore: HostStore
    @ObservationIgnored private let settingKeys: [String]
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var isApplying = false

    public init(cloud: CloudKeyValueStore, defaults: UserDefaults = .standard, hostStore: HostStore? = nil,
                settingKeys: [String], now: @escaping () -> Date = Date.init) {
        self.cloud = cloud
        self.defaults = defaults
        self.hostStore = hostStore ?? HostStore(defaults: defaults)
        self.settingKeys = settingKeys
        self.now = now
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        lastSyncedAt = defaults.object(forKey: Self.lastSyncKey) as? Date
    }

    /// Listens for iCloud, host list and settings changes, then syncs once.
    public func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ object: Any?, _ action: @escaping @MainActor (CloudSync) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        observe(NSUbiquitousKeyValueStore.didChangeExternallyNotification, cloud) { $0.syncNow() }
        observe(HostStore.didChangeHosts, defaults) { $0.localChanged() }
        observe(UserDefaults.didChangeNotification, defaults) { $0.localChanged() }
        if isEnabled { hostStore.migrateTargets(synchronizable: true, routeIDs: hostStore.hosts.flatMap { $0.routes.map(\.id) }) }
        cloud.synchronize()
        syncNow()
    }

    /// Records a local change and, when on, uploads it.
    public func localChanged() {
        guard !isApplying else { return }
        let hostsBefore = hostLedger, settingsBefore = settingsLedger
        let hosts = recordLocalHosts(), settings = recordLocalSettings()
        guard isEnabled, hosts != hostsBefore || settings != settingsBefore else { return }
        syncNow()
    }

    /// Merges this device's records with iCloud's, uploads the result and applies what changed here.
    public func syncNow() {
        guard isEnabled else { return }
        isApplying = true
        defer { isApplying = false }

        let localHosts = recordLocalHosts()
        let remoteHosts = decode([SyncedHost].self, Self.hostsKey) ?? []
        let mergedHosts = SyncMerge.hosts(local: localHosts, remote: remoteHosts, now: now())
        if !Self.sameRecords(mergedHosts, remoteHosts) { cloud.set(try? JSONEncoder().encode(mergedHosts), forKey: Self.hostsKey) }
        hostLedger = mergedHosts
        let live = SyncMerge.liveHosts(mergedHosts)
        if live != hostStore.hosts { onHostsChanged?(live) }

        let localSettings = recordLocalSettings()
        let remoteSettings = decode([String: SyncedSetting].self, Self.settingsKey) ?? [:]
        let mergedSettings = SyncMerge.settings(local: localSettings, remote: remoteSettings)
            .filter { settingKeys.contains($0.key) }
        if mergedSettings != remoteSettings.filter({ settingKeys.contains($0.key) }) {
            var upload = remoteSettings
            upload.merge(mergedSettings) { $1 }
            cloud.set(try? JSONEncoder().encode(upload), forKey: Self.settingsKey)
        }
        settingsLedger = mergedSettings
        for key in settingKeys where SettingValue(defaults.object(forKey: key)) != mergedSettings[key]?.value {
            if let value = mergedSettings[key]?.value { defaults.set(value.object, forKey: key) } else { defaults.removeObject(forKey: key) }
        }

        lastSyncedAt = now()
        defaults.set(lastSyncedAt, forKey: Self.lastSyncKey)
    }

    // MARK: - Local records

    private func recordLocalHosts() -> [SyncedHost] {
        let records = SyncMerge.ledger(hostLedger, hosts: hostStore.hosts, now: now())
        if records != hostLedger { hostLedger = records }
        return records
    }

    private func recordLocalSettings() -> [String: SyncedSetting] {
        let values = settingKeys.reduce(into: [String: SettingValue]()) { $0[$1] = SettingValue(defaults.object(forKey: $1)) }
        let records = SyncMerge.settingsLedger(settingsLedger, values: values, keys: settingKeys, now: now())
        if records != settingsLedger { settingsLedger = records }
        return records
    }

    private var hostLedger: [SyncedHost]? {
        get { defaults.data(forKey: Self.hostLedgerKey).flatMap { try? JSONDecoder().decode([SyncedHost].self, from: $0) } }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.hostLedgerKey) }
    }

    private var settingsLedger: [String: SyncedSetting]? {
        get { defaults.data(forKey: Self.settingsLedgerKey).flatMap { try? JSONDecoder().decode([String: SyncedSetting].self, from: $0) } }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.settingsLedgerKey) }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        cloud.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func sameRecords(_ a: [SyncedHost], _ b: [SyncedHost]) -> Bool {
        a.sorted { $0.id.uuidString < $1.id.uuidString } == b.sorted { $0.id.uuidString < $1.id.uuidString }
    }
}
