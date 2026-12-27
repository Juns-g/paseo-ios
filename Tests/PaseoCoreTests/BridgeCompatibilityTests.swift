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
    private var replies: [Int: (String?, String) -> Void] = [:]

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
                self.runtime.onReply = { [weak self] id, error, value in
                    self?.replies.removeValue(forKey: id)?(error, value)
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
                self.replies[current] = { error, value in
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
    let fixtureDirectory = null;
    let fixtureDirectoryID = "fixture-directory";
    let directoryID = 0;
    let heldPage = "";
    const delayedPages = new Map();
    let exactFolder = false;
    const fixtureFolder = { id: "folder-a", name: " Draft ", colorIndex: 2, updatedAt: 1767225600123 };
    function fixtureAgent(id, folder, project = "project-a", archived = false) {
        return {
            project: project === null ? null : {
                projectKey: project, projectName: "Demo", workspaceName: "Demo workspace",
                checkout: {
                    cwd: "/home/demo/repo", isGit: false, currentBranch: null,
                    remoteUrl: null, isPaseoOwnedWorktree: false, mainRepoRoot: null,
                },
            },
            agent: {
                id, cwd: "/home/demo/repo", provider: "agy-cli", model: null, workspaceId: "workspace-" + id,
                title: "Demo " + id, status: "idle", currentModeId: null, availableModes: [], persistence: null,
                createdAt: fixtureDate, updatedAt: fixtureDate, lastUserMessageAt: null, pendingPermissions: [],
                archivedAt: archived ? fixtureDate : null,
                capabilities: {
                    supportsStreaming: true, supportsSessionPersistence: true, supportsDynamicModes: true,
                    supportsMcpServers: true, supportsReasoningStream: true, supportsToolInvocations: true,
                },
                metadata: { monocodeFolder: folder, otherPlugin: { preserved: true } },
            },
        };
    }
    const fixtureEntries = [
        fixtureAgent("task-a", fixtureFolder), fixtureAgent("task-b", fixtureFolder),
        fixtureAgent("task-c", { ...fixtureFolder, colorIndex: 99 }),
        fixtureAgent("task-d", fixtureFolder, "project-a", true),
        fixtureAgent("task-archived", fixtureFolder, "project-a", true),
        fixtureAgent("task-other", fixtureFolder, "project-b"),
        fixtureAgent("task-standalone", fixtureFolder, null),
    ];
    fixtureEntries.find(e => e.agent.id === "task-other").agent.labels = {
        "paseo.parent-agent-id": "remote-parent", "paseo.parent-server-id": "remote-server",
        "collab.by": "lower-priority", "collab.server": "fixture", parent_agent: "legacy",
    };
    function folderUpdate(entry) {
        if (fixtureDirectory !== null && !entry.agent.archivedAt) {
            fixtureSession(fixtureDirectory, "agent_update", {
                kind: "upsert", subscriptionId: fixtureDirectoryID, ...entry,
            });
        }
    }
    function fixtureReceive(id, frame) {
        setTimeout(() => __paseoWs(id, "message", JSON.stringify(frame)), 0);
    }
    function fixtureSession(id, type, payload) {
        fixtureReceive(id, { type: "session", message: { type, payload } });
    }
    function fixtureInfo(id) {
        fixtureSession(id, "status", {
            status: "server_info", serverId: "fixture", version: "0.22.0",
            features: fixtureSockets.get(id).startsWith("folders")
                ? { ...fixtureFeatures, entityMetadata: true, workspaceMultiplicity: true }
                : fixtureFeatures,
            permissions: fixtureSockets.get(id) === "folders-readonly" ? ["workspace.read"] : undefined,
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
        if (command === "dropFolderSocket" && fixtureDirectory !== null) {
            __paseoWs(fixtureDirectory, "close", null, 1006, "Fixture offline");
            fixtureDirectory = null;
        }
        if (command === "folderChange") {
            const entry = fixtureEntries.find(e => e.agent.id === "task-b");
            entry.agent.metadata.monocodeFolder = { ...fixtureFolder, name: value, updatedAt: 1767225600124 };
            folderUpdate(entry);
        }
        if (command === "directoryHold") heldPage = value;
        if (command === "directoryRelease") {
            delayedPages.get(value)?.();
            delayedPages.delete(value);
        }
        if (command === "directoryDelta" && fixtureDirectory !== null) {
            if (value === "first") {
                folderUpdate({ ...fixtureEntries[0], agent: { ...fixtureEntries[0].agent, title: "New first title" } });
                fixtureSession(fixtureDirectory, "agent_update", {
                    kind: "remove", agentId: "task-b", subscriptionId: fixtureDirectoryID,
                });
                folderUpdate(fixtureAgent("task-live", fixtureFolder));
            } else {
                const entry = fixtureEntries.find(e => e.agent.id === "task-other");
                folderUpdate({ ...entry, agent: { ...entry.agent, title: "New later title" } });
            }
        }
        if (command === "directoryExact") exactFolder = true;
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
                case "legacy":
                case "folders":
                case "folders-readonly":
                case "directory": fixtureInfo(id); break;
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
            __native.post(JSON.stringify({ type: "fixtureProbe", id }));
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
            case "fetch_agents_request": {
                const cursor = message.page?.cursor;
                if (fixtureSockets.get(id) === "directory") {
                    const page = cursor ?? "first";
                    const pageEntries = {
                        first: fixtureEntries.slice(0, 1),
                        second: fixtureEntries.slice(1, 2),
                        third: [fixtureEntries[2], fixtureEntries[5], fixtureEntries[6]],
                    };
                    // The first physical page can be empty while the server still has a cursor.
                    const emptyFirst = fixtureMode === "directory-empty";
                    const nextCursor = page === "first" ? "second" : page === "second" ? "third" : null;
                    const send = () => {
                        if (message.subscribe) {
                            fixtureDirectory = id;
                            fixtureDirectoryID = "fixture-directory-" + ++directoryID;
                        }
                        respond("fetch_agents_response", {
                            entries: emptyFirst && page === "first" ? [] : pageEntries[page],
                            subscriptionId: message.subscribe ? fixtureDirectoryID : undefined,
                            pageInfo: { nextCursor, prevCursor: null, hasMore: nextCursor !== null },
                        });
                    };
                    __native.post(JSON.stringify({ type: "fixturePage", name: page }));
                    if (heldPage === page) delayedPages.set(page, send);
                    else send();
                    break;
                }
                const entries = fixtureEntries.filter(e => (message.filter?.includeArchived || !e.agent.archivedAt) &&
                    (!message.filter?.projectKeys || message.filter.projectKeys.includes(e.project?.projectKey)));
                if (message.subscribe) {
                    fixtureDirectory = id;
                    fixtureDirectoryID = "fixture-directory";
                }
                respond("fetch_agents_response", {
                    entries: cursor ? entries.slice(1) : entries.slice(0, 1),
                    subscriptionId: message.subscribe ? "fixture-directory" : undefined,
                    pageInfo: { nextCursor: cursor || entries.length <= 1 ? null : "fixture-next", prevCursor: null,
                        hasMore: !cursor && entries.length > 1 },
                });
                break;
            }
            case "fetch_agent_request": {
                const entry = fixtureEntries.find(e => e.agent.id === message.agentId);
                const agent = exactFolder && message.agentId === "task-c" ? {
                    ...entry.agent, metadata: { monocodeFolder: { ...fixtureFolder, name: "Exact folder" } },
                } : entry?.agent;
                respond("fetch_agent_response", { agent: agent ?? null, project: entry?.project ?? null, error: null });
                break;
            }
            case "agent.metadata.update.request": {
                const entry = fixtureEntries.find(e => e.agent.id === message.agentId);
                const folder = message.patch.monocodeFolder;
                const accepted = !!entry && message.agentId !== "task-d";
                if (accepted && folder === null) delete entry.agent.metadata.monocodeFolder;
                else if (accepted) entry.agent.metadata.monocodeFolder = folder;
                __native.post(JSON.stringify({
                    type: "fixtureFolderPatch", id: message.agentId, keys: Object.keys(message.patch),
                    folderKeys: folder ? Object.keys(folder).sort() : [], explicitNull: folder === null,
                    folder, preserved: entry?.agent.metadata.otherPlugin.preserved === true,
                }));
                respond("agent.metadata.update.response", {
                    agentId: message.agentId, accepted, metadata: accepted ? entry.agent.metadata : null,
                    error: accepted ? null : "Fixture refused update",
                });
                if (accepted) folderUpdate(entry);
                break;
            }
            case "subscription.release.request":
                respond("subscription.release.response", { subscriptionId: message.subscriptionId });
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
                if (fixtureSockets.get(id) === "folders") {
                    respond("get_providers_snapshot_response", {
                        generatedAt: fixtureDate, entries: [],
                        compactSnapshot: { thinkingSets: [], entries: [{
                            provider: "agy-cli", extends: "acp", source: "custom", label: "Demo ACP", enabled: true,
                            status: "ready", models: [{ id: "agy-cli:demo/example-model", label: "Demo model" }],
                        }] },
                    });
                    break;
                }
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
                __native.post(JSON.stringify({ type: "fixtureRegister", marker: message.token, events: message.preferences?.events }));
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

private struct FixtureFolderPatch: Decodable, Sendable {
    let id: String
    let keys: [String]
    let folderKeys: [String]
    let explicitNull: Bool
    let folder: AgentFolder?
    let preserved: Bool
}

private struct FixtureList: Decodable, Sendable { let count: Int }

@Test func bridgeFolderSnapshotsUpdatesReconnectAndExactWrites() async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    await fixture.fixture("mode", "folders")
    let info: ServerInfo = try await fixture.request("connect", fixtureConnect.replacingOccurrences(of: "false", with: "true"))
    #expect(info.supportsFolders)
    let providers: FixtureProviders = try await fixture.call("providers")
    let provider = try #require(providers.providers.first)
    #expect(provider.id == "agy-cli" && provider.baseProvider == "acp")
    #expect(ModelReference.mark(provider: provider.id, baseProvider: provider.baseProvider) == "antigravity")

    let listed: FixtureList = try await fixture.call("listAgents")
    #expect(listed.count == 5)
    func snapshots() async throws -> [[AgentSummary]] {
        try await fixture.events(of: "agents", as: BridgeEvent.self).compactMap { event in
            if case .agents(true, let agents, _) = event { return agents }
            return nil
        }
    }
    let first = try #require(try await snapshots().last)
    #expect(first.first { $0.id == "task-a" }?.folder?.name == "Draft")
    #expect(first.first { $0.id == "task-b" }?.folder?.updatedAt == 1_767_225_600_123)
    #expect(first.first { $0.id == "task-b" }?.folderProject?.projectKey == "project-a")
    #expect(first.first { $0.id == "task-c" }?.folder == nil)
    #expect(first.first { $0.id == "task-standalone" }?.folderProject == .init(projectKey: nil))

    await fixture.fixture("folderChange", "Changed elsewhere")
    for _ in 0..<100 {
        let events = try await fixture.events(of: "agents", as: BridgeEvent.self)
        if events.contains(where: {
            if case .agents(false, let agents, _) = $0 { return agents.contains { $0.folder?.name == "Changed elsewhere" } }
            return false
        }) { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    let updates = try await fixture.events(of: "agents", as: BridgeEvent.self)
    #expect(updates.contains {
        if case .agents(false, let agents, _) = $0 { return agents.contains { $0.folder?.name == "Changed elsewhere" } }
        return false
    })

    let scope = AgentFolderProject(projectKey: "project-a")
    let inventory: AgentFolderInventory = try await fixture.request("folderAgents", #"{"scope":{"projectKey":"project-a"},"writable":true}"#)
    #expect(Set(inventory.agents.map(\.id)) == ["task-a", "task-b", "task-c", "task-d", "task-archived"])
    #expect(inventory.agents.first { $0.id == "task-d" }?.isArchived == true)
    let standalone: AgentFolderInventory = try await fixture.request("folderAgents", #"{"scope":{},"writable":true}"#)
    #expect(standalone.agents.map(\.id) == ["task-standalone"])

    func write(_ method: String, _ args: PaseoBridge.FolderWrite) async throws -> AgentFolderWriteResult {
        let json = String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
        return try await fixture.request(method, json)
    }
    let renamed = try #require(AgentFolder(id: "folder-a", name: "Reviewed", colorIndex: 8,
                                          customColor: "#AB12CD", updatedAt: 1_767_225_600_456))
    await #expect(throws: BridgeError.self) {
        _ = try await write("setAgentFolder", .init(agentId: "task-a", folder: renamed, scope: scope,
                                                   expectedFolderID: "folder-a", generation: inventory.generation, writable: false))
    }
    await #expect(throws: BridgeError.self) {
        _ = try await write("setAgentFolders", .init(agentIds: ["task-a", "task-a"], folder: renamed, scope: scope,
                                                    expectedFolderID: "folder-a", generation: inventory.generation, writable: true))
    }
    let partial = try await write("setAgentFolders", .init(agentIds: ["task-a", "task-b", "task-archived", "task-d", "task-other"],
                                                          folder: renamed, scope: scope, expectedFolderID: "folder-a",
                                                          generation: inventory.generation, writable: true))
    #expect(partial.succeeded == ["task-a", "task-b", "task-archived"])
    #expect(partial.failed.map(\.id) == ["task-d", "task-other"])
    #expect(partial.refreshFailed.isEmpty)
    let cleared = try await write("setAgentFolder", .init(agentId: "task-b", folder: nil, scope: scope,
                                                         expectedFolderID: "folder-a", generation: inventory.generation, writable: true))
    #expect(cleared.succeeded == ["task-b"])
    let patches = try await fixture.events(of: "fixtureFolderPatch", as: FixtureFolderPatch.self)
    #expect(patches.map(\.id) == ["task-a", "task-b", "task-archived", "task-d", "task-b"])
    #expect(patches.allSatisfy { $0.keys == ["monocodeFolder"] && $0.preserved })
    #expect(patches.first?.folder == renamed)
    #expect(patches.first?.folderKeys == ["colorIndex", "customColor", "id", "name", "updatedAt"])
    #expect(patches.last?.explicitNull == true)
    // Active writes may reconcile through a newer subscribed update. Verify the exact-detail
    // read independently and that the archived write, off that subscription, also posts it.
    let _: [String: String] = try await fixture.call("getAgentDetail", ["agentId": "task-a"])
    let _: [String: String] = try await fixture.call("getAgentDetail", ["agentId": "task-b"])
    let details = try await fixture.events(of: "agentDetail", as: BridgeEvent.self).compactMap { event -> AgentSummary? in
        if case .agentDetail(let agent) = event { return agent }
        return nil
    }
    #expect(details.last { $0.id == "task-a" }?.folder == renamed)
    #expect(details.first { $0.id == "task-archived" }?.folder == renamed)
    #expect(details.first { $0.id == "task-d" }?.folder?.name == "Draft")
    #expect(details.last { $0.id == "task-b" }?.folder == nil)
    #expect(details.last { $0.id == "task-b" } != nil)

    await fixture.fixture("dropFolderSocket", "")
    for _ in 0..<150 {
        if try await snapshots().count >= 2 { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    let reconnected = try #require(try await snapshots().dropFirst().last)
    #expect(reconnected.first { $0.id == "task-a" }?.folder == renamed)
    #expect(reconnected.first { $0.id == "task-b" }?.folder == nil)
    let refreshed: FixtureList = try await fixture.call("listAgents")
    #expect(refreshed.count == 5)
    #expect(try await snapshots().last?.first { $0.id == "task-a" }?.folder == renamed)
    await #expect(throws: BridgeError.self) {
        _ = try await write("setAgentFolder", .init(agentId: "task-a", folder: nil, scope: scope,
                                                   expectedFolderID: "folder-a", generation: inventory.generation, writable: true))
    }
    let final: [FixtureFolderPatch] = try await fixture.events(of: "fixtureFolderPatch", as: FixtureFolderPatch.self)
    #expect(final.count == patches.count)
}

@Test(arguments: ["legacy", "folders-readonly"])
func bridgeFolderWritesNeverSendToUnsupportedOrReadOnlyHost(mode: String) async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    await fixture.fixture("mode", mode)
    let info: ServerInfo = try await fixture.request("connect", fixtureConnect)
    #expect(info.supportsFolders == (mode == "folders-readonly"))
    if mode == "folders-readonly" { #expect(info.folderWriteAllowed == false) }
    await #expect(throws: BridgeError.self) {
        let _: AgentFolderWriteResult = try await fixture.request("setAgentFolder", """
            {"agentId":"task-a","scope":{"projectKey":"project-a"},"expectedFolderID":"folder-a","writable":true,"folder":null}
            """)
    }
    let frames = try await fixture.events(of: "fixtureFolderPatch", as: FixtureFolderPatch.self)
    #expect(frames.isEmpty)
}

private struct FixturePage: Decodable, Sendable { let name: String }

private extension BridgeFixture {
    func waitForPage(_ name: String, count: Int = 1) async throws {
        for _ in 0..<100 {
            if try await events(of: "fixturePage", as: FixturePage.self).filter({ $0.name == name }).count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The fixture never requested page \(name)")
    }

    func directoryEvents() async throws -> [(reset: Bool, agents: [AgentSummary], removals: [String])] {
        try await events(of: "agents", as: BridgeEvent.self).compactMap {
            if case .agents(let reset, let agents, let removals) = $0 { return (reset, agents, removals) }
            return nil
        }
    }

    func waitForDirectoryEvents(_ count: Int) async throws {
        for _ in 0..<150 {
            if try await directoryEvents().count >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The fixture never delivered \(count) directory events")
    }
}

@Test(arguments: [false, true])
func bridgeDirectoryPreviewsOnlyOnAnUncachedColdStart(swiftHasRows: Bool) async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    await fixture.fixture("mode", "directory")
    let connect = fixtureConnect.replacingOccurrences(of: "false", with: "true")
    let _: ServerInfo = try await fixture.request("connect", connect)
    await fixture.fixture("mode", "directory-empty")
    await fixture.fixture("directoryHold", "third")
    let visibility = swiftHasRows ? #"{"hasVisibleAgents":true}"# : "{}"
    async let initial: FixtureList = fixture.request("listAgents", visibility)
    try await fixture.waitForPage("third")
    let preview = try await fixture.directoryEvents()
    #expect(preview.map(\.reset) == (swiftHasRows ? [] : [false]))
    if !swiftHasRows { #expect(preview.first?.agents.map(\.id) == ["task-b"]) }
    await fixture.fixture("directoryHold", "")
    await fixture.fixture("directoryRelease", "third")
    let initialResult = try await initial
    #expect(initialResult.count == 4)
    let loaded = try await fixture.directoryEvents()
    #expect(loaded.map(\.reset) == (swiftHasRows ? [true] : [false, true]))
    #expect(loaded.last?.agents.map(\.id) == ["task-b", "task-c", "task-other", "task-standalone"])
    let remoteChild = try #require(loaded.last?.agents.first { $0.id == "task-other" })
    #expect(remoteChild.parentAgentId == "remote-parent" && remoteChild.parentServerId == "remote-server")

    let refreshed: FixtureList = try await fixture.call("listAgents")
    #expect(refreshed.count == 4)
    #expect(try await fixture.directoryEvents().dropFirst(loaded.count).map(\.reset) == [true])

    await fixture.fixture("mode", "directory")
    await fixture.fixture("dropFolderSocket", "")
    try await fixture.waitForDirectoryEvents(loaded.count + 2)
    #expect(try await fixture.directoryEvents().dropFirst(loaded.count).map(\.reset) == [true, true])

    // A replacement client starts without any JSC visibility history, just like a route switch.
    let _: ServerInfo = try await fixture.request("connect", connect)
    let _: FixtureList = try await fixture.request("listAgents", #"{"hasVisibleAgents":true}"#)
    let reloaded = try await fixture.directoryEvents().dropFirst(loaded.count)
    #expect(reloaded.map(\.reset) == [true, true, true])
    #expect(reloaded.allSatisfy { event in
        event.agents.contains { $0.id == "task-other" && $0.parentAgentId == "remote-parent" && $0.parentServerId == "remote-server" }
    })
}

@Test func bridgeDirectoryKeepsLiveEventsAndExactDetailAcrossWarmPages() async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    await fixture.fixture("mode", "directory")
    let _: ServerInfo = try await fixture.request("connect", fixtureConnect)
    let _: FixtureList = try await fixture.request("listAgents", #"{"hasVisibleAgents":true}"#)

    await fixture.fixture("directoryHold", "first")
    async let refreshing: FixtureList = fixture.call("listAgents")
    try await fixture.waitForPage("first", count: 2)
    await fixture.fixture("directoryDelta", "first")
    try await fixture.waitForDirectoryEvents(2)
    let whileFirstInFlight = try #require(try await fixture.directoryEvents().last)
    #expect(!whileFirstInFlight.reset && whileFirstInFlight.removals == ["task-b"])
    #expect(whileFirstInFlight.agents.map(\.id) == ["task-a", "task-live"])

    await fixture.fixture("directoryHold", "third")
    await fixture.fixture("directoryRelease", "first")
    try await fixture.waitForPage("third", count: 2)
    await fixture.fixture("directoryExact", "")
    let _: [String: String] = try await fixture.call("getAgentDetail", ["agentId": "task-c"])
    await fixture.fixture("directoryDelta", "later")
    try await fixture.waitForDirectoryEvents(3)
    await fixture.fixture("directoryRelease", "third")
    let refreshResult = try await refreshing
    #expect(refreshResult.count == 5)

    let events = try await fixture.directoryEvents()
    #expect(events.map(\.reset) == [true, false, false, true])
    #expect(events[2].agents.map(\.title) == ["New later title"])
    let final = try #require(events.last?.agents)
    #expect(final.map(\.id) == ["task-a", "task-c", "task-other", "task-standalone", "task-live"])
    #expect(final.first { $0.id == "task-a" }?.title == "New first title")
    #expect(final.first { $0.id == "task-other" }?.title == "New later title")
    #expect(final.first { $0.id == "task-c" }?.folder?.name == "Exact folder")
}

@Test(arguments: ["first", "third"])
func bridgeDirectoryDiscardsSupersededPages(heldPage: String) async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    await fixture.fixture("mode", "directory")
    let _: ServerInfo = try await fixture.request("connect", fixtureConnect)
    await fixture.fixture("directoryHold", heldPage)
    async let old: FixtureList = fixture.call("listAgents")
    try await fixture.waitForPage(heldPage)
    let initialEvents = try await fixture.directoryEvents()
    #expect(initialEvents.map(\.reset) == (heldPage == "first" ? [] : [false]))
    await fixture.fixture("directoryHold", "")
    let _: FixtureList = try await fixture.call("listAgents")
    await fixture.fixture("directoryRelease", heldPage)
    if heldPage == "first" {
        // The replaced subscription was released before its bootstrap response arrived.
        do {
            _ = try await old
            Issue.record("The superseded bootstrap should have been cancelled")
        } catch is BridgeError {}
    } else {
        _ = try await old
    }
    #expect(try await fixture.directoryEvents().dropFirst(initialEvents.count).map(\.reset) == [true])
}

@Test func nativeNotificationRegistrationIncludesAllTurnOutcomes() async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    let _: ServerInfo = try await fixture.request("connect", fixtureConnect)
    struct Registration: Decodable, Sendable { let events: [String: Bool]? }
    let token = PushToken.device(Data(repeating: 42, count: 32), environment: .production)
    let _: [String: String] = try await fixture.call("registerPushToken", ["token": token])
    let posts = try await fixture.events(of: "fixtureRegister", as: Registration.self)
    #expect(posts.count == 1)
    #expect(posts.first?.events?["agentError"] == true)
    #expect(posts.first?.events?["agentPermission"] == true)
    #expect(posts.first?.events?["agentFinished"] == true)
}

@Test func foregroundVerifiesExistingSocketWithoutAnotherHello() async throws {
    let fixture = BridgeFixture()
    try await fixture.start()
    defer { fixture.shutdown() }
    let _: ServerInfo = try await fixture.request("connect", fixtureConnect)
    struct Probe: Decodable, Sendable { let type: String }
    let _: [String: String] = try await fixture.call("resumeConnection")
    let probes = try await fixture.events(of: "fixtureProbe", as: Probe.self)
    #expect(probes.count == 1)
    let hellos = try await fixture.events(of: "fixtureHello", as: FixtureHello.self)
    #expect(hellos.count == 1)
}
