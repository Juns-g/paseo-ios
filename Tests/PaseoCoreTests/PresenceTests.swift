import Foundation
import Testing
@testable import PaseoCore

// Build 7 on a relay: every drop (the SDK reconnecting, a route switch) reached the screens at once —
// a "正在连接…" capsule pushed the list down, the files and terminal lists reloaded and swapped to a
// spinner or an error. A drop now shows nothing for `ConnectionPresence.grace`, and loaded content
// stays through drops and failed reloads.

private let t0 = Date(timeIntervalSince1970: 1_000_000)

@Test func aShortDropKeepsTheHostOnlineAndSilent() {
    var presence = ConnectionPresence()
    _ = presence.update(connected: true, now: t0)
    let deadline = presence.update(connected: false, now: t0 + 1)
    #expect(deadline == t0 + 1 + ConnectionPresence.grace)
    #expect(presence.isOnline)
    #expect(!presence.isOffline)
    presence.settle(now: t0 + 2.5)               // early timer: nothing yet
    #expect(presence.isOnline)
    #expect(presence.update(connected: true, now: t0 + 3) == nil)
    presence.settle(now: t0 + 10)               // a stale timer after reconnecting changes nothing
    #expect(presence.isOnline)
    #expect(!presence.isOffline)
}

@Test func flappingEverySecondNeverGoesOffline() {
    var presence = ConnectionPresence()
    _ = presence.update(connected: true, now: t0)
    var states: [Bool] = []
    for second in 1...20 {
        let now = t0 + Double(second)
        _ = presence.update(connected: second.isMultiple(of: 2), now: now)
        presence.settle(now: now)
        states.append(presence.isOnline && !presence.isOffline)
    }
    #expect(states.allSatisfy { $0 })
}

@Test func awayPastTheGraceIsOffline() {
    var presence = ConnectionPresence()
    _ = presence.update(connected: true, now: t0)
    _ = presence.update(connected: false, now: t0 + 1)
    _ = presence.update(connected: false, now: t0 + 2)     // connecting → disconnected keeps the first drop time
    presence.settle(now: t0 + 4)
    #expect(!presence.isOnline)
    #expect(presence.isOffline)
    _ = presence.update(connected: true, now: t0 + 9)
    #expect(presence.isOnline)
    #expect(!presence.isOffline)
}

@Test func aFirstConnectIsNotOnlineButOnlySaysOfflineAfterTheGrace() {
    var presence = ConnectionPresence()
    let deadline = presence.update(connected: false, now: t0)
    #expect(!presence.isOnline)
    #expect(!presence.isOffline)
    presence.settle(now: deadline!)
    #expect(presence.isOffline)
}

@Test func loadedContentSurvivesFailedReloadsAndOutages() {
    var load = RetainedLoad<[String]>()
    guard case .loading = load.display(isOffline: false) else { Issue.record("first load shows a spinner"); return }
    load.succeed(["a", "b"])
    load.fail("未连接到 mini")
    #expect(load.value == ["a", "b"])
    #expect(load.error == nil)
    #expect(load.staleError == "未连接到 mini")
    guard case .loaded(let shown) = load.display(isOffline: true) else { Issue.record("kept while offline"); return }
    #expect(shown == ["a", "b"])
    load.succeed(["c"])
    #expect(load.staleError == nil)
}

@Test func withNothingLoadedOfflineThenErrorThenSpinner() {
    var load = RetainedLoad<[String]>()
    load.fail("超时")
    if case .offline = load.display(isOffline: true) {} else { Issue.record("offline wins over a first error") }
    if case .failed(let message) = load.display(isOffline: false) { #expect(message == "超时") } else { Issue.record("error") }
}

@Test func modifyOnlyTouchesLoadedContent() {
    var load = RetainedLoad<[Int]>()
    load.modify { $0.append(1) }
    #expect(load.value == nil)
    load.succeed([1])
    load.modify { $0.append(2) }
    #expect(load.value == [1, 2])
}

@Test func probesUseTheirOwnClientId() {
    let app = "paseo-ios-bee95cc8"
    #expect(ProbeIdentity.clientId(for: app) != app)
    #expect(ProbeIdentity.clientId(for: app).hasPrefix(app))
}

@Test func aFolderTrailStartsAtTheWorkspaceAndElidesTheMiddle() {
    #expect(FilePath.trail("docs/current", workspace: "example-workspace") == "example-workspace/docs/current")
    #expect(FilePath.trail(".", workspace: "example-workspace") == "example-workspace")
    #expect(FilePath.trail("./a/b/", workspace: "w") == "w/a/b")
    #expect(FilePath.trail("projects/personal/storage/docs/current", workspace: "example-workspace") == "example-workspace/…/docs/current")
}

@MainActor
@Test func theSDKReconnectingDoesNotReachTheScreens() async throws {
    let defaults = UserDefaults(suiteName: "paseo.tests.\(UUID().uuidString)")!
    let store = AppStore(appVersion: "test", hostStore: HostStore(defaults: defaults))
    let session = store.addTestSession(HostConfig(id: UUID(), name: "Byte", kind: .pairing))
    session.handle(.connection(status: "connected", error: nil))
    #expect(session.isOnline)
    // A relay hiccup: down, then back within the grace.
    session.handle(.connection(status: "disconnected", error: "socket closed"))
    #expect(session.connection != .connected)
    #expect(session.isOnline)
    #expect(!session.isOffline)
    session.handle(.connection(status: "connected", error: nil))
    #expect(session.isOnline)
    #expect(!session.isOffline)
}
