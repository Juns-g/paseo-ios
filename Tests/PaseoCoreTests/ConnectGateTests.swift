import Foundation
import Testing
@testable import PaseoCore

/// A notification answer wakes the app in the background: `AppStore.start()`, then the answer's loop
/// calling `reconnectIfNeeded()`, the scene becoming active, network reports, and the replaced client's
/// own SDK reconnect cycle all ask to connect. Only one connect may be in flight per host (build 9 on a
/// device opened two relay sockets with the same client id that kept closing each other).
@MainActor @Test func oneConnectInFlightPerHostWhateverAsks() {
    let lan = HostRoute(kind: .direct), relay = HostRoute(kind: .pairing)
    let host = HostConfig(id: UUID(), name: "mini", routes: [lan, relay], serverId: "srv")
    let session = HostSession(host: host, context: .init(
        routes: { [(lan, "127.0.0.1:9"), (relay, "127.0.0.1:9")] }, clientId: "test", appVersion: "test",
        autoReconnect: { true }, allowsMutations: { false }, record: { _, _ in }))
    defer { session.stop(persisting: false) }

    session.start()
    #expect(session.connectStarts == 1)
    #expect(session.connection == .connecting)
    #expect(session.connectInFlight)

    // The answer's loop.
    for _ in 0..<20 { session.reconnectIfNeeded() }
    // The client being replaced reports its own reconnect cycle; it must not flip the state.
    session.handle(.connection(status: "disconnected", error: "socket closed"))
    session.handle(.connection(status: "connecting", error: nil))
    session.handle(.connection(status: "connected", error: nil))
    #expect(session.connection == .connecting)
    session.reconnectIfNeeded()
    // The scene becoming active (`AppStore.didBecomeActive`) and network reports.
    session.upgradeRoute()
    session.networkChanged(hasLocalNetwork: false)
    session.networkChanged(hasLocalNetwork: true)
    #expect(session.connectStarts == 1)

    // An explicit restart (a dead socket, a route change) replaces the one in flight: still one at a time.
    session.reconnectNow()
    #expect(session.connectStarts == 2)
    #expect(session.connectInFlight)

    // Going to the background drops the attempt; the next request starts one again.
    session.suspendAttempts()
    #expect(!session.connectInFlight)
    #expect(session.connection == .disconnected(nil))
    session.reconnectIfNeeded()
    session.reconnectIfNeeded()
    #expect(session.connectStarts == 3)
}

@Test func pushOnlyResponsesFollowTheF3Contract() throws {
    func push(_ object: [String: Any]) -> PermissionPush? { PermissionPush(userInfo: ["permission": object]) }
    let approval = try #require(push(["requestId": "r1", "kind": "approval", "title": "Write"]))
    #expect(try NotificationAnswer.approve.response(push: approval).get() == PermissionResponse(behavior: .allow))
    #expect(try NotificationAnswer.deny.response(push: approval).get()
        == PermissionResponse(behavior: .deny, message: "Denied from notification"))
    guard case .failure(.needsApp) = NotificationAnswer.option(index: 0).response(push: approval) else {
        Issue.record("an option can't answer an approval")
        return
    }

    let question = try #require(push([
        "requestId": "r2", "kind": "question", "title": "用哪个？", "answerKey": "数据库",
        "options": [["id": "Postgres (recommended for production workloads)", "label": "Postgres (recommended…"]],
        "allowsText": true,
    ]))
    #expect(try NotificationAnswer.option(index: 0).response(push: question).get()
        == PermissionResponse(behavior: .allow, answers: ["数据库": "Postgres (recommended for production workloads)"]))
    #expect(try NotificationAnswer.text("SQLite").response(push: question).get()
        == PermissionResponse(behavior: .allow, answers: ["数据库": "SQLite"]))
    #expect(NotificationAnswer.option(index: 1).response(push: question) == .failure(.needsApp("没有这个选项")))
    guard case .failure(.needsApp) = NotificationAnswer.approve.response(push: question) else {
        Issue.record("approve can't answer a question")
        return
    }
    // Without the answers key there is nothing to answer under.
    let keyless = try #require(push(["requestId": "r3", "kind": "question", "title": "Q", "options": [["id": "A", "label": "A"]]]))
    #expect(NotificationAnswer.option(index: 0).response(push: keyless) == .failure(.needsApp("无法读取这个问题")))
}

@Test func answerLogKeepsTheLastTwentyAndSurvivesRelaunch() throws {
    let defaults = try #require(UserDefaults(suiteName: "answer-log-\(UUID().uuidString)"))
    for index in 0..<25 { AnswerLog.record("阶段", "第 \(index) 步", defaults) }
    let log = AnswerLog.load(defaults)
    #expect(log.entries.count == AnswerLog.limit)
    #expect(log.entries.first?.result == "第 5 步")
    #expect(log.entries.last?.result == "第 24 步")
    #expect(log.entries.map(\.date) == log.entries.map(\.date).sorted())
}
