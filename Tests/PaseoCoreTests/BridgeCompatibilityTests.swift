import CryptoKit
import Foundation
import Testing
@testable import PaseoCore

/// The generated SDK runs in the app's real JavaScriptCore host. This fixture substitutes
/// only the daemon-facing socket and Keychain, with an ephemeral signing identity.
private final class BridgeFixture: @unchecked Sendable {
    let runtime = JSRuntime()
    let key = Curve25519.Signing.PrivateKey()
    private var pins: [String: String] = [:]
    private var posts: [[String: Any]] = []
    private var requestId = 0

    func start() async throws {
        let url = try #require(Bundle.module.url(forResource: "paseo-bridge", withExtension: "js"))
        let bridge = try String(contentsOf: url, encoding: .utf8)
        try await withCheckedThrowingContinuation { (call: CheckedContinuation<Void, Error>) in
            runtime.queue.async { [self] in
                self.runtime.deviceKey = { [key = self.key] in key }
                self.runtime.devicePin = { [weak self] scope, update in
                    if !update.isEmpty { self?.pins[scope] = update }
                    return self?.pins[scope] ?? "null"
                }
                self.runtime.onPost = { [weak self] json in
                    if let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
                        self?.posts.append(object)
                    }
                }
                call.resume(with: Result { try self.runtime.load(script: bridge + "\n" + Self.script) })
            }
        }
    }

    func call<T: Decodable & Sendable>(_ method: String, _ args: [String: String] = [:]) async throws -> T {
        let data = try JSONEncoder().encode(args)
        return try await request(method, String(decoding: data, as: UTF8.self))
    }

    func request<T: Decodable & Sendable>(_ method: String, _ json: String) async throws -> T {
        try await withCheckedThrowingContinuation { call in
            runtime.queue.async {
                self.requestId += 1
                let current = self.requestId
                self.runtime.onReply = { id, error, value in
                    guard id == current else { return }
                    if let error { call.resume(throwing: BridgeError.remote(error)) }
                    else { call.resume(with: Result { try JSONDecoder().decode(T.self, from: Data(value.utf8)) }) }
                }
                self.runtime.call("call", on: "__paseo", [current, method, json])
            }
        }
    }

    func fixture(_ command: String, _ value: String) async {
        await withCheckedContinuation { call in
            runtime.queue.async {
                self.runtime.call("__fixture", [command, value])
                call.resume()
            }
        }
    }

    func events<T: Decodable & Sendable>(of type: String, as _: T.Type) async throws -> [T] {
        try await withCheckedThrowingContinuation { call in
            runtime.queue.async {
                call.resume(with: Result {
                    try self.posts.filter { ($0["type"] as? String) == type }.map {
                        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: $0))
                    }
                })
            }
        }
    }

    func shutdown() {
        runtime.queue.async { self.runtime.shutdown() }
    }

    private static let script = #"""
    const fixtureSockets = new Map();
    const fixtureFeatures = {
        ownedSubscriptions: true, explicitEventSubscriptions: true,
        agentMessageQueue: true, nonAgentMessageQueue: true, creationLifecycle: true,
        projectlessWorkspaces: true, providerSubagents: true, projectedSubagentTimeline: true,
    };
    const fixtureDate = "2026-01-01T00:00:00Z";
    const fixtureNonce = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
    const fixtureDaemonKey = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=";
    let fixtureMode = "auth";
    let feed = null;
    function fixtureReceive(id, frame) {
        setTimeout(() => __paseoWs(id, "message", JSON.stringify(frame)), 0);
    }
    function fixtureSession(id, type, payload) {
        fixtureReceive(id, { type: "session", message: { type, payload } });
    }
    function fixtureInfo(id) {
        fixtureSession(id, "status", {
            status: "server_info", serverId: "fixture", version: "0.22.0",
            features: fixtureFeatures,
        });
    }
    function fixtureChild(parentAgentId, id, status = "running") {
        return {
            id, parentAgentId, provider: "custom-fixture", title: "Fixture " + id,
            description: "Synthetic task", status, toolCallId: null,
            createdAt: fixtureDate, updatedAt: fixtureDate,
        };
    }
    const fixtureAttachment = { type: "uploaded_file", id: "fixture-file", fileName: "fixture.png",
        mimeType: "image/png", size: 4, path: "/fixture/image", role: "image" };
    const fixtureQueued = { id: "remote-message", seq: 1, enqueuedAt: fixtureDate, text: "Fixture queued",
        attachments: [fixtureAttachment], sender: { kind: "user" }, held: true, state: "queued" };
    globalThis.__fixture = (command, value) => {
        if (command === "mode") fixtureMode = value;
        if (command === "child" && feed !== null) {
            fixtureSession(feed, "agent.provider_subagents.update", {
                kind: "upsert", subagent: fixtureChild(value, "shared", "completed"),
                subscriptionId: "fixture-feed",
            });
        }
    };
    __native.wsOpen = (id) => {
        fixtureSockets.set(id, fixtureMode);
        setTimeout(() => __paseoWs(id, "open"), 0);
    };
    __native.wsClose = (id, code, reason) => {
        setTimeout(() => __paseoWs(id, "close", null, code, reason), 0);
    };
    __native.wsSend = (id, text) => {
        const frame = JSON.parse(text);
        if (frame.type === "hello") {
            __native.post(JSON.stringify({
                type: "fixtureHello", clientId: frame.clientId, key: frame.device?.publicKeyB64,
                auth: frame.capabilities.device_auth, projectless: frame.capabilities.projectless_workspaces,
            }));
            switch (fixtureSockets.get(id)) {
                case "legacy": fixtureInfo(id); break;
                case "refused":
                    fixtureReceive(id, { type: "hello.rejected", reason: "auth_required", accepts: ["device_auth", "invite"] });
                    __native.wsClose(id, 4401, "Authentication required");
                    break;
                default: fixtureReceive(id, {
                    type: "hello.challenge", serverId: "fixture", daemonPublicKeyB64: fixtureDaemonKey,
                    nonce: fixtureNonce,
                });
            }
            return;
        }
        if (frame.type === "hello.proof") {
            __native.post(JSON.stringify({ type: "fixtureProof", signature: frame.signatureB64 }));
            fixtureInfo(id);
            return;
        }
        if (frame.type === "ping") {
            fixtureReceive(id, { type: "pong" });
            return;
        }
        const message = frame.message;
        if (!message) return;
        const respond = (type, payload) => fixtureSession(id, type, { requestId: message.requestId, ...payload });
        switch (message.type) {
            case "ping":
                respond("pong", { serverReceivedAt: Date.now(), serverSentAt: Date.now() });
                break;
            case "project.list.request":
                respond("project.list.response", { projects: [] });
                break;
            case "get_daemon_config_request":
                respond("get_daemon_config_response", { config: null, error: "fixture", requestId: message.requestId });
                break;
            case "workspace.create.request": {
                const config = message.agent.config;
                const valid = message.source.kind === "managed_directory" && !message.source.projectId &&
                    !config.cwd && config.provider === "custom-fixture" && config.model === "custom-fixture:route/gpt-6";
                const cwd = "/fixture/workspace";
                respond("workspace.create.response", {
                    setupTerminalId: null, error: valid ? null : "Unexpected workspace request",
                    workspace: {
                        id: "workspace", projectId: null, projectDisplayName: null, projectRootPath: null,
                        projectKind: null, workspaceDirectory: cwd, workspaceKind: "directory",
                        name: "Managed fixture", status: "done", activityAt: null, gitRuntime: null, githubRuntime: null,
                    },
                    agent: {
                        id: "created", cwd, provider: config.provider, model: config.model,
                        createdAt: fixtureDate, updatedAt: fixtureDate, lastUserMessageAt: null,
                        status: "idle", capabilities: {
                            supportsStreaming: true, supportsSessionPersistence: true, supportsDynamicModes: true,
                            supportsMcpServers: true, supportsReasoningStream: true, supportsToolInvocations: true,
                        }, currentModeId: null, availableModes: [],
                        pendingPermissions: [], persistence: null, title: null, workspaceId: "workspace",
                    },
                });
                break;
            }
            case "get_providers_snapshot_request":
                respond("get_providers_snapshot_response", {
                    generatedAt: fixtureDate, entries: [{
                        provider: "custom-fixture", source: "custom", extends: "antigravity",
                        label: "Fixture provider", enabled: true, status: "ready",
                        models: [{
                            provider: "custom-fixture", id: "custom-fixture:route/gpt-6",
                            label: "Fixture model", aliases: ["fixture-alias"],
                        }],
                    }],
                });
                break;
            case "plugin.rpc.invoke.request":
                if (message.pluginId === "host-overview" && message.method === "host.overview") {
                    respond("plugin.rpc.invoke.response", { output: {
                        sampledAt: fixtureDate, host: { hostname: "fixture", platform: "darwin", osRelease: "fixture",
                            osVersion: "fixture", arch: "arm64", machine: "fixture", uptimeSeconds: 0 },
                        cpu: { model: "fixture", cores: 4, usagePercent: 0, loadAverage: [0, 0, 0] },
                        memory: { totalBytes: 100, usedBytes: 99, availableBytes: 1 },
                        disks: [], versions: { daemon: "0.22.0", node: "fixture" }, providers: [],
                    } });
                }
                break;
            case "register_push_token":
                __native.post(JSON.stringify({ type: "fixtureRegister", marker: message.token }));
                break;
            case "push.unregister.request":
                respond("push.unregister.response", {});
                break;
            case "send_agent_message_request": {
                const queued = message.activeTurnBehavior === "queue";
                const allowed = message.messageId === "fixture-message";
                respond("send_agent_message_response", {
                    agentId: message.agentId, accepted: allowed, error: allowed ? null : "Fixture refused",
                    ...(queued ? { deliveryStatus: "queued", messageId: message.messageId } : {}),
                });
                break;
            }
            case "agent.queue.sync.request":
                respond("agent.queue.sync.response", {
                    subscriptionId: "fixture-queue",
                    sync: { mode: "snapshot", epoch: "fixture-queue-epoch", headSeq: 1 },
                    snapshot: { items: [{ seq: 1, value: fixtureQueued }], meta: { held: true } },
                    error: null,
                });
                break;
            case "agent.queue.promote.request":
                respond("agent.queue.promote.response", {
                    agentId: message.agentId, messageId: message.messageId,
                    promoted: true, dispatchedIds: [message.messageId], error: null,
                });
                break;
            case "agent.queue.withdraw.request":
                respond("agent.queue.withdraw.response", {
                    agentId: message.agentId, messageId: message.messageId,
                    withdrawn: true, item: fixtureQueued, error: null,
                });
                fixtureSession(id, "agent.queue.update", {
                    subscriptionId: "fixture-queue", epoch: "fixture-queue-epoch", prevSeq: 1, seq: 2,
                    event: { upserts: [], removals: [{ id: fixtureQueued.id, seq: 2 }], meta: { held: false } },
                });
                break;
            case "session.events.set_subscription.request":
                if (message.events.includes("agent.provider_subagents.update")) {
                    feed = id;
                    respond("session.events.set_subscription.response", { subscriptionId: "fixture-feed" });
                }
                break;
            case "agent.provider_subagents.list.request":
                respond("agent.provider_subagents.list.response", {
                    parentAgentId: message.parentAgentId,
                    subagents: [fixtureChild(message.parentAgentId, "shared"), fixtureChild(message.parentAgentId, "sibling")],
                    error: null,
                });
                break;
            case "agent.provider_subagents.timeline.get.request": {
                const seq = message.direction === "before" ? 1 : 2;
                respond("agent.provider_subagents.timeline.get.response", {
                    parentAgentId: message.parentAgentId, subagentId: message.subagentId,
                    provider: "custom-fixture", direction: message.direction, projection: "projected",
                    epoch: "fixture-epoch", startCursor: { seq, epoch: "fixture-epoch" },
                    endCursor: { seq, epoch: "fixture-epoch" }, reset: false, staleCursor: false, gap: false,
                    window: { minSeq: 1, maxSeq: 2, nextSeq: 3 },
                    hasOlder: seq > 1, hasNewer: false, error: null,
                    rows: [{ seq, timestamp: fixtureDate, item: {
                        type: "assistant_message", text: message.parentAgentId + "/" + message.subagentId,
                    } }],
                });
                break;
            }
        }
    };
    """#
}

private struct FixtureHello: Decodable, Sendable {
    let clientId: String
    let key: String
    let auth: Bool
    let projectless: Bool
}

private struct FixtureProof: Decodable, Sendable { let signature: String }
private struct FixturePing: Decodable, Sendable { let rttMs: Int }
private struct FixtureCreated: Decodable, Sendable { let agentId: String }
private struct FixtureOverview: Decodable, Sendable { let overview: HostOverview }
private struct FixtureProviders: Decodable, Sendable { let providers: [ProviderInfo] }
private struct FixtureRegistration: Decodable, Sendable { let marker: String }

private let fixtureConnect = #"{"target":"127.0.0.1:18741","clientId":"fixture-client","reconnect":false}"#

@Test func bridgeDeviceAuthenticationAndProbeIsolation() async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    let info: ServerInfo = try await fixture.request("connect", fixtureConnect)
    #expect(info.sdkVersion == "0.22.0")
    #expect(info.deviceAuthenticated == true)

    let response: ServerInfo = try await fixture.call("probe", ["target": "127.0.0.1:18741", "clientId": "fixture-client-probe"])
    #expect(response.serverId == info.serverId)
    let live: FixturePing = try await fixture.call("ping")
    #expect(live.rttMs >= 0)
    let hellos = try await fixture.events(of: "fixtureHello", as: FixtureHello.self)
    #expect(hellos.count == 2)
    #expect(Set(hellos.map(\.clientId)).count == 2)
    #expect(hellos.allSatisfy { $0.auth && $0.projectless && $0.key == fixture.key.publicKey.rawRepresentation.base64EncodedString() })

    let context = Data("paseo-device-auth/1\0fixture\0AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\0AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=".utf8)
    let proofs = try await fixture.events(of: "fixtureProof", as: FixtureProof.self)
    #expect(proofs.count == 2)
    for proof in proofs {
        let signature = try #require(Data(base64Encoded: proof.signature))
        #expect(fixture.key.publicKey.isValidSignature(signature, for: context))
    }

    await fixture.fixture("mode", "legacy")
    await #expect(throws: BridgeError.self) {
        let _: ServerInfo = try await fixture.request("connect", fixtureConnect)
    }
    await fixture.fixture("mode", "refused")
    do {
        let _: ServerInfo = try await fixture.request("connect", fixtureConnect)
        Issue.record("Expected a refusal")
    } catch {
        #expect(error.localizedDescription.contains("主机要求设备认证"))
    }
}

@Test func bridgeWorkspaceQueueAndProviderChildContracts() async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    await fixture.fixture("mode", "legacy")
    let info: ServerInfo = try await fixture.request("connect", fixtureConnect)
    #expect(info.deviceAuthenticated == false)
    #expect(info.canStandalone == true)
    #expect(info.canEnqueue == true)

    let catalog: FixtureProviders = try await fixture.call("providers")
    #expect(catalog.providers.first?.id == "custom-fixture")
    #expect(catalog.providers.first?.baseProvider == "antigravity")
    #expect(catalog.providers.first?.models.first?.id == "custom-fixture:route/gpt-6")
    #expect(catalog.providers.first?.models.first?.aliases == ["fixture-alias"])
    let host: FixtureOverview = try await fixture.call("hostOverview")
    #expect(host.overview.cpu.cores == 4)
    let _: [String: String] = try await fixture.call("registerPushToken", ["token": "fixture-marker"])
    let _: [String: String] = try await fixture.call("unregisterPushToken", ["token": "fixture-marker"])
    let registration = try await fixture.events(of: "fixtureRegister", as: FixtureRegistration.self)
    #expect(registration.first?.marker == "fixture-marker")

    let created: FixtureCreated = try await fixture.request("createConversation", """
        {"workspace":{"kind":"standalone"},"provider":"custom-fixture","model":"custom-fixture:route/gpt-6",
         "prompt":"Fixture prompt","idempotencyKey":"fixture-creation"}
        """)
    #expect(created.agentId == "created")
    let queued: MessageAdmission = try await fixture.call("sendMessage", [
        "agentId": "created", "text": "Fixture", "behavior": "queue", "messageId": "fixture-message",
    ])
    #expect(queued.queued)
    let steer: MessageAdmission = try await fixture.call("sendMessage", [
        "agentId": "created", "text": "Fixture", "behavior": "steer", "messageId": "fixture-message",
    ])
    #expect(!steer.queued)
    await #expect(throws: BridgeError.self) {
        let _: MessageAdmission = try await fixture.call("sendMessage", [
            "agentId": "created", "text": "Fixture", "behavior": "interrupt", "messageId": "rejected",
        ])
    }

    let _: [String: String] = try await fixture.call("watchQueue", ["agentId": "created"])
    let promoted: MessageAdmission = try await fixture.call("promoteQueue", [
        "agentId": "created", "messageId": "remote-message", "behavior": "steer",
    ])
    #expect(!promoted.queued)
    let draft: QueuedDraft = try await fixture.request(
        "withdrawQueue", #"{"agentId":"created","messageId":"remote-message","edit":true}"#
    )
    #expect(draft.text == "Fixture queued")
    #expect(draft.attachments.first?.contains("uploaded_file") == true)

    for parentId in ["parent-a", "parent-b"] {
        let _: [String: String] = try await fixture.call("watchProviderChildren", ["parentId": parentId])
    }
    try await Task.sleep(for: .milliseconds(50))
    await fixture.fixture("child", "parent-b")
    try await Task.sleep(for: .milliseconds(50))
    let snapshots = try await fixture.events(of: "serverQueue", as: BridgeEvent.self)
    let queueVersions = snapshots.compactMap { event -> ServerQueue? in
        if case .serverQueue("created", let queue) = event { return queue }
        return nil
    }
    #expect(queueVersions.contains { $0.held && $0.items.first?.attachmentCount == 1 })
    #expect(queueVersions.last?.items.isEmpty == true && queueVersions.last?.held == false)
    let lists = try await fixture.events(of: "providerChildren", as: BridgeEvent.self)
    var children: [String: [ProviderChild]] = [:]
    for case let .providerChildren(parentId, list) in lists { children[parentId] = list.children }
    #expect(Set(children["parent-a"]?.map(\.id) ?? []) == ["shared", "sibling"])
    #expect(children["parent-a"]?.first { $0.id == "shared" }?.status == "running")
    #expect(children["parent-b"]?.first { $0.id == "shared" }?.status == "completed")
    #expect(children["parent-b"]?.first { $0.id == "sibling" }?.status == "running")

    let tail: ProviderChildPage = try await fixture.call("providerChildTimeline", [
        "parentId": "parent-b", "childId": "shared", "direction": "tail",
    ])
    #expect(tail.hasOlder && tail.rows.first?.text == "parent-b/shared")
    let older: ProviderChildPage = try await fixture.call("providerChildTimeline", [
        "parentId": "parent-b", "childId": "shared", "direction": "before", "cursor": try #require(tail.start),
    ])
    #expect(!older.hasOlder && older.rows.first?.seq == 1)
}
