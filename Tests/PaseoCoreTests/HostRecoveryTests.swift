import Foundation
import Network
import Testing
@testable import PaseoCore

/// Drive HostSession, JavaScriptCore, the real SDK and URLSession together, without a daemon or credentials.
@MainActor private final class RecoveryPeer {
    private let listener: NWListener
    private var sockets: [NWConnection] = []
    var hellos = 0
    var lists = 0
    var helloDelay: Duration = .zero
    var firstPageDelay: Duration = .zero
    var rejectUntil: ContinuousClock.Instant?
    var target: String { "127.0.0.1:\(listener.port!.rawValue)" }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { connection.cancel(); return }
                self.sockets.append(connection)
                connection.start(queue: .main)
                self.read(connection)
            }
        }
        listener.start(queue: .main)
    }

    func ready() async throws {
        try await eventually { (self.listener.port?.rawValue ?? 0) > 0 }
    }

    func cut() { sockets.forEach { $0.forceCancel() } }
    func stop() { listener.cancel(); cut() }

    private func read(_ socket: NWConnection) {
        socket.receiveMessage { [weak self] data, _, _, error in
            MainActor.assumeIsolated {
                guard let self, error == nil, let data,
                      let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                self.respond(frame, socket)
                self.read(socket)
            }
        }
    }

    private func respond(_ frame: [String: Any], _ socket: NWConnection) {
        func send(_ value: [String: Any], delay: Duration = .zero) {
            let data = try! JSONSerialization.data(withJSONObject: value)
            Task {
                try? await Task.sleep(for: delay)
                let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
                let context = NWConnection.ContentContext(identifier: "reply", metadata: [metadata])
                socket.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
            }
        }
        let message = frame["message"] as? [String: Any]
        func reply(_ type: String, _ fields: [String: Any], delay: Duration = .zero) {
            var payload = fields
            payload["requestId"] = message?["requestId"]
            send(["type": "session", "message": ["type": type, "payload": payload]], delay: delay)
        }
        let page: [String: Any] = ["nextCursor": NSNull(), "prevCursor": NSNull(), "hasMore": false]
        switch (message?["type"] ?? frame["type"]) as? String {
        case "hello":
            hellos += 1
            if let rejectUntil, .now < rejectUntil { socket.forceCancel(); return }
            reply("status", ["status": "server_info", "version": "0.22.4", "serverId": "fixture",
                             "features": ["ownedSubscriptions": true]], delay: helloDelay)
        case "ping": send(["type": "pong"])
        case "fetch_agents_request":
            lists += 1
            reply("fetch_agents_response", ["entries": [], "pageInfo": page, "subscriptionId": "dir-\(lists)"],
                  delay: lists == 1 ? firstPageDelay : .zero)
        case "fetch_workspaces_request":
            reply("fetch_workspaces_response", ["entries": [], "pageInfo": page, "subscriptionId": "ws"])
        case "get_providers_snapshot_request":
            reply("get_providers_snapshot_response", ["generatedAt": "2026-01-01T00:00:00Z", "entries": []])
        case "subscription.release.request": reply("subscription.release.response", ["subscriptionId": message?["subscriptionId"] ?? "dir"])
        default: break
        }
    }

    func session(alternate: RecoveryPeer? = nil) -> HostSession {
        let primary = HostRoute(kind: .direct)
        var routes = [(primary, target)]
        if let alternate { routes.append((HostRoute(kind: .pairing), alternate.target)) }
        let host = HostConfig(id: UUID(), name: "fixture", routes: routes.map(\.0), serverId: "fixture")
        return HostSession(host: host, context: .init(routes: { routes }, clientId: "fixture", appVersion: "test",
            autoReconnect: { true }, allowsMutations: { false }, record: { _, _ in }))
    }
}

@MainActor private func eventually(seconds: Int = 4, _ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while !predicate() && .now < deadline { try await Task.sleep(for: .milliseconds(40)) }
    try #require(predicate())
}

@MainActor @Test func recoveryKeepsSlowPrimaryHandshake() async throws {
    let peer = try RecoveryPeer(), alternate = try RecoveryPeer()
    defer { peer.stop(); alternate.stop() }
    try await peer.ready()
    try await alternate.ready()
    alternate.helloDelay = .seconds(12)
    let session = peer.session(alternate: alternate)
    defer { session.stop(persisting: false) }
    session.start()
    try await eventually { session.agentsAreLive }
    peer.helloDelay = .seconds(4)
    peer.cut()
    try await eventually { peer.hellos >= 2 }
    try await eventually(seconds: 6) { session.connection == .connected && session.agentsAreLive }
    #expect(peer.hellos == 2)
    #expect(session.connectStarts == 1)
}

@MainActor @Test func recoveryOverlappingDirectoryReadsKeepTransportOnline() async throws {
    let peer = try RecoveryPeer()
    defer { peer.stop() }
    try await peer.ready()
    peer.firstPageDelay = .milliseconds(850)
    let session = peer.session()
    defer { session.stop(persisting: false) }
    session.start()
    try await eventually { peer.lists == 1 }
    await session.refresh()
    try await eventually { session.agentsAreLive }
    try await Task.sleep(for: .seconds(1))
    #expect(session.connection == .connected)
    #expect(session.activeRoute != nil)
    #expect(peer.hellos == 1)
    #expect(peer.lists == 1)
}

@MainActor @Test func recoveryColdStartAfterAttemptTimeout() async throws {
    let peer = try RecoveryPeer()
    defer { peer.stop() }
    try await peer.ready()
    peer.rejectUntil = .now + .seconds(23)
    let session = peer.session()
    defer { session.stop(persisting: false) }
    session.start()
    try await eventually(seconds: 29) { session.connection == .connected && session.agentsAreLive }
    #expect(session.connectStarts == 2)
}

@MainActor @Test func recoverySwitchesWhenOnlyAlternateIsReachable() async throws {
    let peer = try RecoveryPeer(), alternate = try RecoveryPeer()
    defer { peer.stop(); alternate.stop() }
    try await peer.ready()
    try await alternate.ready()
    alternate.helloDelay = .milliseconds(300)
    let session = peer.session(alternate: alternate)
    defer { session.stop(persisting: false) }
    session.start()
    try await eventually { session.agentsAreLive }
    peer.rejectUntil = .now + .seconds(30)
    peer.cut()
    try await eventually(seconds: 7) { session.activeRoute?.kind == .pairing && session.agentsAreLive }
    #expect(session.connection == .connected)
}
