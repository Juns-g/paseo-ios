import Foundation
import Testing
@testable import PaseoCore

private let mini = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let laptop = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

// MARK: - Merge on add

@Test func aTargetReachingAKnownDaemonBecomesAnotherRoute() {
    let lan = HostRoute(id: mini, kind: .direct)
    let hosts = [HostConfig(id: mini, name: "mini", routes: [lan], serverId: "srv-mini"),
                 HostConfig(id: laptop, name: "Laptop", routes: [HostRoute(id: laptop, kind: .pairing)], serverId: "srv-laptop")]
    let targets = [mini: "192.168.1.20:6767", laptop: "relay://laptop-offer"]
    let lookup = { (id: UUID) in targets[id] }
    // mini's relay link: same daemon, new route.
    #expect(HostMerge.decide(serverId: "srv-mini", target: "relay://mini-offer", hosts: hosts, targetOf: lookup) == .attach(hostID: mini))
    // Another daemon: a new host.
    #expect(HostMerge.decide(serverId: "srv-new", target: "10.0.0.2:6767", hosts: hosts, targetOf: lookup) == .create)
    // The very same target again (spaces don't matter), whatever the daemon says.
    #expect(HostMerge.decide(serverId: "srv-mini", target: " 192.168.1.20:6767\n", hosts: hosts, targetOf: lookup) == .alreadyAdded(hostID: mini))
    // Unreachable (no identity): a new host, learned later.
    #expect(HostMerge.decide(serverId: nil, target: "relay://mini-offer", hosts: hosts, targetOf: lookup) == .create)
    // A host whose identity isn't known yet doesn't absorb anything.
    let unknown = [HostConfig(id: mini, name: "mini", kind: .direct)]
    #expect(HostMerge.decide(serverId: "srv-mini", target: "relay://mini-offer", hosts: unknown, targetOf: lookup) == .create)
}

// MARK: - Route order and the race

@Test func lanRoutesComeFirstThenInTheOrderAdded() {
    let relay = HostRoute(kind: .pairing), lan = HostRoute(kind: .direct), lan2 = HostRoute(kind: .direct)
    #expect(RoutePlan.ordered([relay, lan, lan2]).map(\.id) == [lan.id, lan2.id, relay.id])
    #expect(RoutePlan.ordered([]).isEmpty)
}

@Test func theFirstRouteToConnectWinsUnlessLanIsStillOnItsWay() {
    // [LAN, relay]
    var race = RouteRace(count: 2)
    #expect(race.decision == .pending)
    // LAN first: nothing preferred is pending, take it at once.
    race.record(0, connected: true)
    #expect(race.decision == .chosen(0))

    // Relay first while LAN is pending: wait out the window…
    race = RouteRace(count: 2)
    race.record(1, connected: true)
    #expect(race.decision == .wait)
    // …LAN arrives within it: LAN.
    race.record(0, connected: true)
    #expect(race.decision == .chosen(0))

    // Relay first and the window passes: relay.
    race = RouteRace(count: 2)
    race.record(1, connected: true)
    race.closeWindow()
    #expect(race.decision == .chosen(1))

    // LAN fails (away from home): relay as soon as it connects, no wait.
    race = RouteRace(count: 2)
    race.record(0, connected: false)
    #expect(race.decision == .pending)
    race.record(1, connected: true)
    #expect(race.decision == .chosen(1))

    // Everything fails.
    race = RouteRace(count: 2)
    race.record(1, connected: false)
    race.record(0, connected: false)
    #expect(race.decision == .allFailed)
    #expect(RouteRace(count: 0).decision == .allFailed)

    // A result can't change once recorded.
    race = RouteRace(count: 1)
    race.record(0, connected: true)
    race.record(0, connected: false)
    #expect(race.decision == .chosen(0))
}

@Test func networkChangesFailOverOrSwitchBack() {
    // On LAN and Wi-Fi is gone: race the others now.
    #expect(RoutePlan.onPathChange(active: .direct, routeCount: 2, hasLocalNetwork: false) == .failover)
    #expect(RoutePlan.onPathChange(active: .direct, routeCount: 2, hasLocalNetwork: true) == .none)
    // On relay and back on Wi-Fi: try LAN.
    #expect(RoutePlan.onPathChange(active: .pairing, routeCount: 2, hasLocalNetwork: true) == .upgrade)
    #expect(RoutePlan.onPathChange(active: .pairing, routeCount: 2, hasLocalNetwork: false) == .none)
    // One route, or not connected: the SDK's own reconnect handles it.
    #expect(RoutePlan.onPathChange(active: .direct, routeCount: 1, hasLocalNetwork: false) == .none)
    #expect(RoutePlan.onPathChange(active: nil, routeCount: 2, hasLocalNetwork: true) == .none)
}

// MARK: - Migration

@Test func hostsSavedBeforeRoutesKeepTheirTargetAsRouteOne() throws {
    // As builds before routes saved them: no routes, no serverId.
    let saved = #"[{"id":"00000000-0000-0000-0000-00000000000A","name":"Mac mini","kind":"direct","isEnabled":true},"# +
        #"{"id":"00000000-0000-0000-0000-00000000000B","name":"Laptop","kind":"pairing","isEnabled":false}]"#
    let hosts = try JSONDecoder().decode([HostConfig].self, from: Data(saved.utf8))
    // Route 1 has the host's own id, so its Keychain item (account = host id) still matches.
    #expect(hosts[0].routes == [HostRoute(id: mini, kind: .direct)])
    #expect(hosts[1].routes == [HostRoute(id: laptop, kind: .pairing)])
    #expect(hosts.allSatisfy { $0.serverId == nil && !$0.isLegacy })
    #expect(hosts[1].kind == .pairing && !hosts[1].isEnabled)

    // Saved again with a learned identity and a second route; older builds still find `kind`.
    var mini = hosts[0]
    mini.serverId = "srv-mini"
    mini.routes.append(HostRoute(kind: .pairing))
    let data = try JSONEncoder().encode([mini])
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    #expect(json[0]["kind"] as? String == "direct")
    let back = try JSONDecoder().decode([HostConfig].self, from: data)
    #expect(back == [mini])
    #expect(back[0].routes.count == 2)
}

@Test func storedHostsRoundTripTheirRoutes() throws {
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let store = HostStore(defaults: defaults)
    let host = HostConfig(id: mini, name: "mini", routes: [HostRoute(id: mini, kind: .direct), HostRoute(kind: .pairing)],
                          serverId: "srv-mini")
    store.hosts = [host]
    #expect(HostStore(defaults: defaults).hosts == [host])
}
