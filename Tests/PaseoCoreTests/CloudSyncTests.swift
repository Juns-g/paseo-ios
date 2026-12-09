import Foundation
import Testing
@testable import PaseoCore

private let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
private let c = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!
private let t0 = Date(timeIntervalSince1970: 1_000_000)

private func record(_ id: UUID, _ name: String, at seconds: Double, serverId: String? = nil, order: Int = 0) -> SyncedHost {
    SyncedHost(HostConfig(id: id, name: name, routes: [HostRoute(id: id, kind: .direct)], serverId: serverId),
               order: order, modifiedAt: t0.addingTimeInterval(seconds))
}

private final class FakeCloud: CloudKeyValueStore {
    var values: [String: Data] = [:]
    var writes = 0
    func data(forKey key: String) -> Data? { values[key] }
    func set(_ data: Data?, forKey key: String) { writes += 1; values[key] = data }
    func synchronize() -> Bool { true }
}

private func freshDefaults() -> UserDefaults {
    let name = "CloudSyncTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

// MARK: - Merge

@Test func newerRecordWinsEitherWay() {
    let older = record(a, "old", at: 0), newer = record(a, "new", at: 10)
    #expect(SyncMerge.hosts(local: [older], remote: [newer], now: t0).map(\.name) == ["new"])
    #expect(SyncMerge.hosts(local: [newer], remote: [older], now: t0).map(\.name) == ["new"])
}

@Test func tombstoneRemovesAnOlderHostButNotANewerEdit() {
    let deleted = SyncedHost.tombstone(a, at: t0.addingTimeInterval(5))
    let merged = SyncMerge.hosts(local: [record(a, "mini", at: 0), record(b, "laptop", at: 0, order: 1)],
                                 remote: [deleted], now: t0)
    #expect(SyncMerge.liveHosts(merged).map(\.id) == [b])
    #expect(merged.contains { $0.id == a && $0.isDeleted })
    // Edited after the deletion elsewhere: the edit stays.
    let edited = SyncMerge.hosts(local: [record(a, "renamed", at: 9)], remote: [deleted], now: t0)
    #expect(SyncMerge.liveHosts(edited).map(\.name) == ["renamed"])
    // Same time: the deletion wins, on both sides.
    let tie = SyncedHost.tombstone(a, at: t0)
    #expect(SyncMerge.liveHosts(SyncMerge.hosts(local: [record(a, "x", at: 0)], remote: [tie], now: t0)).isEmpty)
    #expect(SyncMerge.liveHosts(SyncMerge.hosts(local: [tie], remote: [record(a, "x", at: 0)], now: t0)).isEmpty)
}

@Test func oldTombstonesArePruned() {
    let stale = SyncedHost.tombstone(a, at: t0)
    let later = t0.addingTimeInterval(SyncMerge.tombstoneLifetime + 1)
    #expect(SyncMerge.hosts(local: [stale], remote: [], now: later).isEmpty)
}

@Test func sameDaemonAddedOnTwoDevicesBecomesOneHostEverywhere() {
    let phone = record(b, "mini (phone)", at: 0, serverId: "srv-1")
    let pad = record(a, "mini (pad)", at: 3, serverId: "srv-1", order: 1)
    let onPhone = SyncMerge.hosts(local: [phone], remote: [pad], now: t0)
    let onPad = SyncMerge.hosts(local: [pad], remote: [phone], now: t0)
    #expect(onPhone == onPad)
    // The smaller id stays; the other becomes a tombstone so neither device re-uploads it.
    #expect(SyncMerge.liveHosts(onPhone).map(\.id) == [a])
    #expect(onPhone.first { $0.id == b }?.isDeleted == true)
}

@Test func unionKeepsOrderAndRenumbers() {
    let merged = SyncMerge.hosts(local: [record(a, "A", at: 0, order: 0), record(c, "C", at: 0, order: 5)],
                                 remote: [record(b, "B", at: 0, order: 2)], now: t0)
    #expect(SyncMerge.liveHosts(merged).map(\.name) == ["A", "B", "C"])
    #expect(merged.filter { !$0.isDeleted }.map(\.order) == [0, 1, 2])
}

@Test func ledgerStampsOnlyChangesAndTombstonesRemovals() {
    let hostA = HostConfig(id: a, name: "A", kind: .direct), hostB = HostConfig(id: b, name: "B", kind: .pairing)
    // First sync on a device: seeded, so the cloud wins ties.
    let seeded = SyncMerge.ledger(nil, hosts: [hostA, hostB], now: t0)
    #expect(seeded.allSatisfy { $0.modifiedAt == SyncMerge.seedDate })
    var renamed = hostB
    renamed.name = "B2"
    let later = t0.addingTimeInterval(60)
    let next = SyncMerge.ledger(seeded, hosts: [renamed], now: later)
    #expect(next.first { $0.id == b }?.modifiedAt == later)
    #expect(next.first { $0.id == a }?.isDeleted == true)
    #expect(SyncMerge.ledger(next, hosts: [renamed], now: later.addingTimeInterval(9)) == next)
}

@Test func settingsMergeByTimeAndUnsetKeysNeverOverride() {
    let keys = ["pref.theme", "pref.haptics"]
    // A fresh device that never touched these keeps no records for them.
    #expect(SyncMerge.settingsLedger(nil, values: [:], keys: keys, now: t0).isEmpty)
    let local = ["pref.theme": SyncedSetting(value: .string("dark"), modifiedAt: t0.addingTimeInterval(5))]
    let remote = ["pref.theme": SyncedSetting(value: .string("light"), modifiedAt: t0),
                  "pref.haptics": SyncedSetting(value: .bool(false), modifiedAt: t0)]
    let merged = SyncMerge.settings(local: local, remote: remote)
    #expect(merged["pref.theme"]?.value == .string("dark"))
    #expect(merged["pref.haptics"]?.value == .bool(false))
}

// MARK: - Engine

@MainActor @Test func syncUploadsHostsWithoutDeviceIdentityAndAppliesRemote() throws {
    let defaults = freshDefaults(), cloud = FakeCloud()
    let store = HostStore(defaults: defaults)
    let clientId = store.clientId
    store.activeHostID = a
    store.hosts = [HostConfig(id: a, name: "mini", kind: .direct)]
    defaults.set("dark", forKey: "pref.theme")
    defaults.set(true, forKey: "pref.notSynced")

    let sync = CloudSync(cloud: cloud, defaults: defaults, settingKeys: ["pref.theme"], now: { t0 })
    var applied: [HostConfig]?
    sync.onHostsChanged = { applied = $0; store.hosts = $0 }
    sync.syncNow()

    let blob = String(decoding: try #require(cloud.values[CloudSync.hostsKey]), as: UTF8.self)
    #expect(blob.contains("mini"))
    let all = cloud.values.values.map { String(decoding: $0, as: UTF8.self) }.joined()
    #expect(!all.contains(clientId))
    #expect(!all.contains("activeHost"))
    #expect(!all.contains("notSynced"))
    #expect(all.contains("dark"))
    #expect(applied == nil) // nothing new came down
    #expect(sync.lastSyncedAt == t0)

    // Another device adds a host and switches the theme later.
    var remote = try JSONDecoder().decode([SyncedHost].self, from: cloud.values[CloudSync.hostsKey]!)
    remote.append(record(b, "laptop", at: 100, order: 1))
    cloud.values[CloudSync.hostsKey] = try JSONEncoder().encode(remote)
    cloud.values[CloudSync.settingsKey] = try JSONEncoder().encode(
        ["pref.theme": SyncedSetting(value: .string("light"), modifiedAt: t0.addingTimeInterval(100))])
    sync.syncNow()
    #expect(applied?.map(\.name) == ["mini", "laptop"])
    #expect(store.hosts.map(\.name) == ["mini", "laptop"])
    #expect(defaults.string(forKey: "pref.theme") == "light")
    // Device-only values are untouched.
    #expect(store.clientId == clientId)
    #expect(store.activeHostID == a)

    // Applying what came down is not itself a local change: no new upload.
    let writes = cloud.writes
    sync.localChanged()
    sync.syncNow()
    #expect(cloud.writes == writes)
}

@MainActor @Test func switchedOffNeitherUploadsNorDownloads() throws {
    let defaults = freshDefaults(), cloud = FakeCloud()
    defaults.set(false, forKey: CloudSync.enabledKey)
    let store = HostStore(defaults: defaults)
    store.hosts = [HostConfig(id: a, name: "mini", kind: .direct)]
    cloud.values[CloudSync.hostsKey] = try JSONEncoder().encode([record(b, "laptop", at: 100)])
    let sync = CloudSync(cloud: cloud, defaults: defaults, settingKeys: ["pref.theme"], now: { t0 })
    var applied = false
    sync.onHostsChanged = { _ in applied = true }
    #expect(!sync.isEnabled)

    defaults.set("dark", forKey: "pref.theme")
    store.hosts = [HostConfig(id: a, name: "mini 2", kind: .direct)]
    sync.localChanged()
    sync.syncNow()
    #expect(cloud.writes == 0)
    #expect(!applied)
    #expect(sync.lastSyncedAt == nil)
    #expect(store.hosts.map(\.name) == ["mini 2"])
}

@MainActor @Test func localDeletionUploadsATombstone() throws {
    let defaults = freshDefaults(), cloud = FakeCloud()
    let store = HostStore(defaults: defaults)
    store.hosts = [HostConfig(id: a, name: "mini", kind: .direct), HostConfig(id: b, name: "laptop", kind: .direct)]
    var clock = t0
    let sync = CloudSync(cloud: cloud, defaults: defaults, settingKeys: [], now: { clock })
    sync.syncNow()
    clock = t0.addingTimeInterval(30)
    store.hosts = [HostConfig(id: b, name: "laptop", kind: .direct)]
    sync.localChanged()
    let uploaded = try JSONDecoder().decode([SyncedHost].self, from: cloud.values[CloudSync.hostsKey]!)
    #expect(uploaded.first { $0.id == a }?.isDeleted == true)
    #expect(uploaded.first { $0.id == a }?.modifiedAt == clock)
    #expect(SyncMerge.liveHosts(uploaded).map(\.id) == [b])
}
