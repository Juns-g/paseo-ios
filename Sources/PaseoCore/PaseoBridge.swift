import Foundation

/// Async Swift API over the bundled Paseo SDK running in JavaScriptCore.
/// Requests and events are JSON-decoded on the JS queue; `onEvent` receives
/// typed, already-coalesced events there and decides where to hop.
public final class PaseoBridge: @unchecked Sendable {
    private let runtime = JSRuntime()
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var nextRequest = 1
    private let terminalBatch = TerminalStreamBatcher()

    /// `onTerminal` gets terminal stream chunks on the main thread, batched per burst. They never
    /// go through `onEvent`'s JSON channel (see `TerminalStreamBatcher`).
    public init(
        onEvent: @escaping @Sendable (BridgeEvent) -> Void,
        onLog: @escaping @Sendable (String, String) -> Void = { _, _ in },
        onTerminal: @escaping @MainActor @Sendable (String, [TerminalChunk]) -> Void = { _, _ in }
    ) {
        let batch = terminalBatch
        runtime.onTerminal = { id, kind, data in
            guard batch.append(TerminalChunk(kind: kind, data: data), for: id) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for (id, chunks) in batch.drain() { onTerminal(id, chunks) }
                }
            }
        }
        runtime.onPost = { json in
            do {
                onEvent(try JSONDecoder().decode(BridgeEvent.self, from: Data(json.utf8)))
            } catch {
                onLog("error", "undecodable event: \(error)")
            }
        }
        runtime.onReply = { [weak self] id, error, json in
            guard let continuation = self?.pending.removeValue(forKey: id) else { return }
            if let error {
                let prefix = "[auth] "
                let timeout = "[timeout] "
                if error.hasPrefix(prefix) {
                    continuation.resume(throwing: BridgeError.authentication(String(error.dropFirst(prefix.count))))
                } else if error.hasPrefix(timeout) {
                    continuation.resume(throwing: BridgeError.connectionTimeout(String(error.dropFirst(timeout.count))))
                } else {
                    continuation.resume(throwing: BridgeError.remote(error))
                }
            } else {
                continuation.resume(returning: Data(json.utf8))
            }
        }
        runtime.onLog = onLog
    }

    /// Creates the JS context and evaluates the bundle.
    public func start() async throws {
        guard let url = Bundle.module.url(forResource: "paseo-bridge", withExtension: "js") else {
            throw BridgeError.runtime("paseo-bridge.js missing from bundle")
        }
        let script = try String(contentsOf: url, encoding: .utf8)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            runtime.queue.async {
                continuation.resume(with: Result { try self.runtime.load(script: script) })
            }
        }
    }

    /// Tears down sockets and the context. Pending requests fail.
    public func shutdown() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            runtime.queue.async {
                self.runtime.shutdown()
                for continuation in self.pending.values {
                    continuation.resume(throwing: BridgeError.runtime("已关闭"))
                }
                self.pending.removeAll()
                continuation.resume()
            }
        }
    }

    // MARK: - Calls

    /// `reconnect` lets the SDK reconnect on its own after a dropped socket.
    public func connect(target: String, clientId: String, appVersion: String, reconnect: Bool = true) async throws -> ServerInfo {
        try await request("connect", ConnectArgs(target: target, clientId: clientId, appVersion: appVersion, reconnect: reconnect))
    }

    /// An image file on the host (read-only). Throws "File is too large to display" past `maxBytes`.
    public func readImage(cwd: String, path: String, maxBytes: Int) async throws -> Data {
        let reply: ImageReply = try await request("readImage", ImageArgs(cwd: cwd, path: path, maxBytes: maxBytes))
        guard let data = Data(base64Encoded: reply.base64) else { throw BridgeError.runtime("图片数据无效") }
        return data
    }

    /// A file's size from its directory listing (read-only), or nil.
    public func fileSize(cwd: String, path: String) async throws -> Int? {
        let reply: SizeReply = try await request("fileSize", ["cwd": cwd, "path": path])
        return reply.size
    }

    /// Connects one route (`slot`) without making it the active connection; routes race this way.
    /// Returns its daemon's info and connect time.
    public func attempt(slot: String, target: String, clientId: String, appVersion: String, reconnect: Bool = true, serverId: String? = nil) async throws -> ServerInfo {
        try await request("attempt", AttemptArgs(slot: slot, target: target, clientId: clientId, appVersion: appVersion, reconnect: reconnect, serverId: serverId))
    }

    /// Makes a connected attempt the active connection and drops every other attempt.
    public func adopt(slot: String, fallback: Bool = false) async throws -> ServerInfo {
        struct Adoption: Encodable { let slot: String; let fallback: Bool }
        return try await request("adopt", Adoption(slot: slot, fallback: fallback))
    }

    public func dropAttempt(slot: String) async {
        _ = try? await raw("dropAttempt", ["slot": slot])
    }

    /// Drops every attempt still connecting (the app is going to the background).
    public func dropAttempts() async {
        _ = try? await raw("dropAttempts", [String: String]())
    }

    /// Connects once to learn which daemon `target` reaches, then closes.
    public func probe(target: String, clientId: String, appVersion: String, serverId: String? = nil) async throws -> ServerInfo {
        try await request("probe", ConnectArgs(target: target, clientId: clientId, appVersion: appVersion, reconnect: false, serverId: serverId))
    }

    public func resumeConnection() async throws {
        try await perform("resumeConnection", [String: String]())
    }

    public func disconnect() async throws {
        try await perform("disconnect", [String: String]())
    }

    /// Fetches the agent directory and keeps it live. The list itself arrives as an
    /// `.agents(reset: true, …)` event, ordered with later updates. Returns the count.
    @discardableResult
    public func listAgents() async throws -> Int {
        try await listAgents(hasVisibleAgents: false)
    }

    @discardableResult
    func listAgents(hasVisibleAgents: Bool) async throws -> Int {
        let reply: CountReply = try await request("listAgents", ["hasVisibleAgents": hasVisibleAgents])
        return reply.count
    }

    /// Loads the timeline tail and subscribes. Rows arrive as a `.timeline(reset: true, …)`
    /// event followed by live batches. Returns the tail row count.
    @discardableResult
    public func openTimeline(agentId: String) async throws -> Int {
        let reply: CountReply = try await request("openTimeline", ["agentId": agentId])
        return reply.count
    }

    public func loadOlder(agentId: String) async throws -> OlderPage {
        try await request("loadOlder", ["agentId": agentId])
    }

    public func closeTimeline(agentId: String) async throws {
        try await perform("closeTimeline", ["agentId": agentId])
    }

    /// Keeps the workspace pin set live; pins arrive as `.pins` events. Returns the pinned count.
    @discardableResult
    public func listPins() async throws -> Int {
        let reply: CountReply = try await request("listPins", [String: String]())
        return reply.count
    }

    /// The newest conversation (possibly archived) of each of these pinned workspaces, where found.
    public func pinnedAgents(workspaceIds: [String]) async throws -> [AgentSummary] {
        let reply: AgentsReply = try await request("pinnedAgents", ["workspaceIds": workspaceIds])
        return reply.agents
    }

    public func listArchived(preview: Bool = false) async throws -> [AgentSummary] {
        let reply: AgentsReply = try await request("listArchived", ["preview": preview])
        return reply.agents
    }

    /// `steer` adds the message to a running turn instead of interrupting it. The daemon keeps one
    /// receipt per `messageId`, so sending the same message again never duplicates it.
    @discardableResult
    public func sendMessage(agentId: String, text: String, behavior: SendBehavior, messageId: String,
                            images: [OutgoingImage] = [], attachments: [String] = [],
                            legacyAutoSend: Bool = false) async throws -> MessageAdmission {
        try await request("sendMessage", SendArgs(agentId: agentId, text: text, behavior: behavior.rawValue,
                          messageId: messageId, images: images.isEmpty ? nil : images,
                          attachments: attachments.isEmpty ? nil : attachments, legacyAutoSend: legacyAutoSend))
    }

    func watchProviderChildren(_ parentId: String) async throws {
        try await perform("watchProviderChildren", ["parentId": parentId])
    }

    func unwatchProviderChildren(_ parentId: String) async throws {
        try await perform("unwatchProviderChildren", ["parentId": parentId])
    }

    func providerChildTimeline(parentId: String, childId: String, direction: String, cursor: String?) async throws -> ProviderChildPage {
        var args = ["parentId": parentId, "childId": childId, "direction": direction]
        args["cursor"] = cursor
        return try await request("providerChildTimeline", args)
    }

    func watchQueue(_ agentId: String) async throws {
        try await perform("watchQueue", ["agentId": agentId])
    }

    func unwatchQueue(_ agentId: String) async throws {
        try await perform("unwatchQueue", ["agentId": agentId])
    }

    func withdrawQueue(agentId: String, messageId: String, edit: Bool) async throws -> QueuedDraft {
        try await request("withdrawQueue", WithdrawArgs(agentId: agentId, messageId: messageId, edit: edit))
    }

    func promoteQueue(agentId: String, messageId: String, behavior: SendBehavior) async throws -> MessageAdmission {
        try await request("promoteQueue", ["agentId": agentId, "messageId": messageId, "behavior": behavior.rawValue])
    }

    public func archiveAgent(_ agentId: String) async throws {
        try await perform("archiveAgent", ["agentId": agentId])
    }

    public func unarchiveAgent(_ agentId: String) async throws {
        try await perform("unarchiveAgent", ["agentId": agentId])
    }

    public func deleteAgent(_ agentId: String) async throws {
        try await perform("deleteAgent", ["agentId": agentId])
    }

    func folderAgents(in scope: AgentFolderProject, writable: Bool) async throws -> AgentFolderInventory {
        struct Args: Encodable { let scope: AgentFolderProject; let writable: Bool }
        return try await request("folderAgents", Args(scope: scope, writable: writable))
    }

    func getAgentDetail(_ agentId: String) async throws {
        try await perform("getAgentDetail", ["agentId": agentId])
    }

    func setAgentFolder(_ folder: AgentFolder?, agentId: String, scope: AgentFolderProject, expectedFolderID: String?, generation: Int, writable: Bool) async throws -> AgentFolderWriteResult {
        try await request("setAgentFolder", FolderWrite(agentId: agentId, folder: folder, scope: scope, expectedFolderID: expectedFolderID,
                                                        generation: generation, writable: writable))
    }

    func setAgentFolders(_ folder: AgentFolder?, agentIds: [String], scope: AgentFolderProject, expectedFolderID: String, generation: Int, writable: Bool) async throws -> AgentFolderWriteResult {
        try await request("setAgentFolders", FolderWrite(agentIds: agentIds, folder: folder, scope: scope, expectedFolderID: expectedFolderID,
                                                        generation: generation, writable: writable))
    }

    struct FolderWrite: Encodable {
        var agentId: String? = nil
        var agentIds: [String]? = nil
        let folder: AgentFolder?
        let scope: AgentFolderProject
        let expectedFolderID: String?
        let generation: Int
        let writable: Bool

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: Key.self)
            try fields.encodeIfPresent(agentId, forKey: .agentId)
            try fields.encodeIfPresent(agentIds, forKey: .agentIds)
            try fields.encode(folder, forKey: .folder)
            try fields.encode(scope, forKey: .scope)
            try fields.encode(expectedFolderID, forKey: .expectedFolderID)
            try fields.encode(generation, forKey: .generation)
            try fields.encode(writable, forKey: .writable)
        }

        private enum Key: String, CodingKey { case agentId, agentIds, folder, scope, expectedFolderID, generation, writable }
    }

    public func renameAgent(_ agentId: String, to name: String) async throws {
        try await perform("renameAgent", ["agentId": agentId, "name": name])
    }

    public func renameWorkspace(_ workspaceId: String, to title: String) async throws {
        try await perform("renameWorkspace", ["workspaceId": workspaceId, "title": title])
    }

    public func addLabels(_ labels: [String: String], to agentId: String) async throws {
        try await perform("addLabels", LabelArgs(agentId: agentId, labels: labels))
    }

    public func setPinned(_ pinned: Bool, workspaceId: String) async throws {
        try await perform("setPinned", PinArgs(workspaceId: workspaceId, pinned: pinned))
    }

    public func markRead(_ agentId: String) async throws {
        try await perform("markRead", ["agentId": agentId])
    }

    public func markUnread(workspaceId: String) async throws {
        try await perform("markUnread", ["workspaceId": workspaceId])
    }

    public enum AgentSetting: String, Sendable {
        case mode = "setMode", model = "setModel", thinking = "setThinking"
    }

    public func set(_ setting: AgentSetting, to id: String, for agentId: String) async throws {
        try await perform(setting.rawValue, ["agentId": agentId, "id": id])
    }

    /// Round trip to the daemon in milliseconds.
    public func ping() async throws -> Int {
        let reply: PingReply = try await request("ping", [String: String]())
        return reply.rttMs
    }

    public func launchOptions() async throws -> LaunchOptions {
        try await request("launchOptions", [String: String]())
    }

    public func providers(cwd: String?) async throws -> [ProviderInfo] {
        var args: [String: String] = [:]
        args["cwd"] = cwd
        let reply: ProvidersReply = try await request("providers", args)
        return reply.providers
    }

    /// Creates a workspace on the project directory with its first agent; returns the agent id.
    public func createConversation(_ launch: LaunchRequest) async throws -> String {
        let reply: CreatedReply = try await request("createConversation", launch)
        return reply.agentId
    }

    /// Live workspaces of a project, newest first (at most 20).
    public func workspaceChoices(projectId: String) async throws -> [WorkspaceOption] {
        let reply: WorkspacesReply = try await request("workspaceChoices", ["projectId": projectId])
        return reply.workspaces
    }

    /// The checkout at `cwd`, its Paseo worktrees and branch suggestions (read only).
    public func worktreeOptions(cwd: String) async throws -> WorktreeOptions {
        try await request("worktreeOptions", ["cwd": cwd])
    }

    public func checkoutStatus(cwd: String) async throws -> CheckoutStatus {
        try await request("checkoutStatus", ["cwd": cwd])
    }

    public func checkoutDiff(cwd: String, mode: DiffMode) async throws -> CheckoutDiff {
        try await request("checkoutDiff", ["cwd": cwd, "mode": mode.rawValue])
    }

    public func rewindAgent(agentId: String, messageId: String, mode: RewindMode) async throws {
        try await perform("rewindAgent", ["agentId": agentId, "messageId": messageId, "mode": mode.rawValue])
    }

    public func cancelAgent(agentId: String) async throws {
        try await perform("cancelAgent", ["agentId": agentId])
    }

    /// Answers a pending permission; the JS side shapes the daemon's `AgentPermissionResponse`.
    /// `timeoutMs` caps the wait for the daemon's confirmation (default 15 s).
    public func respondToPermission(agentId: String, requestId: String, response: PermissionResponse, timeoutMs: Int? = nil) async throws {
        try await perform("respondToPermission", RespondArgs(
            agentId: agentId, requestId: requestId, behavior: response.behavior.rawValue, actionId: response.actionId,
            message: response.message, answers: response.answers, forSession: response.forSession ? true : nil, timeoutMs: timeoutMs))
    }

    // MARK: - Terminals

    public func listTerminals(cwd: String, workspaceId: String?) async throws -> [TerminalInfo] {
        let reply: TerminalsReply = try await request("listTerminals", WorkspaceArgs(cwd: cwd, workspaceId: workspaceId))
        return reply.terminals
    }

    public func createTerminal(cwd: String, workspaceId: String?, rows: Int?, cols: Int?) async throws -> TerminalInfo {
        let reply: TerminalReply = try await request("createTerminal", CreateTerminalArgs(cwd: cwd, workspaceId: workspaceId, rows: rows, cols: cols))
        return reply.terminal
    }

    /// Subscribes with a restore: the screen arrives as a `.restore` chunk, then live `.output`.
    /// Attaching again replaces the earlier subscription (reconnects, route switches).
    public func attachTerminal(_ terminalId: String, rows: Int?, cols: Int?) async throws {
        try await perform("attachTerminal", AttachTerminalArgs(terminalId: terminalId, rows: rows, cols: cols))
    }

    public func detachTerminal(_ terminalId: String) async {
        _ = try? await raw("detachTerminal", ["terminalId": terminalId])
    }

    public func killTerminal(_ terminalId: String) async throws {
        try await perform("killTerminal", ["terminalId": terminalId])
    }

    /// Keystrokes, fire-and-forget (no reply hop), in order with other calls on the JS queue.
    public func terminalInput(_ terminalId: String, _ text: String) {
        runtime.queue.async { self.runtime.call("terminalInput", on: "__paseo", [terminalId, text]) }
    }

    public func terminalResize(_ terminalId: String, rows: Int, cols: Int) {
        runtime.queue.async { self.runtime.call("terminalResize", on: "__paseo", [terminalId, rows, cols]) }
    }

    // MARK: - Files (read only)

    public func listDirectory(cwd: String, path: String) async throws -> DirectoryListing {
        try await request("listDirectory", ["cwd": cwd, "path": path])
    }

    public func readFile(cwd: String, path: String, maxBytes: Int) async throws -> FileContent {
        let reply: FileReply = try await request("readFile", ImageArgs(cwd: cwd, path: path, maxBytes: maxBytes))
        guard let data = Data(base64Encoded: reply.base64) else { throw BridgeError.runtime("文件数据无效") }
        return FileContent(kind: reply.kind, mime: reply.mime, data: data)
    }

    public func downloadToken(cwd: String, path: String) async throws -> FileDownload {
        try await request("downloadToken", ["cwd": cwd, "path": path])
    }

    /// The `host-overview` plugin's machine stats; throws when the daemon has no such plugin.
    public func hostOverview() async throws -> HostOverview {
        let reply: OverviewReply = try await request("hostOverview", [String: String]())
        return reply.overview
    }

    /// Each provider's quota usage (`supported` false on daemons too old to report it).
    public func usageReports(forceRefresh: Bool = false) async throws -> HostUsage {
        let reply: UsageReply = try await request("usageReports", ["forceRefresh": forceRefresh])
        return HostUsage(supported: reply.supported, reports: reply.reports)
    }

    /// Registers a push token with the daemon (no reply; the daemon leases it and a later register renews it).
    public func registerPushToken(_ token: String) async throws {
        try await perform("registerPushToken", ["token": token])
    }

    public func unregisterPushToken(_ token: String) async throws {
        try await perform("unregisterPushToken", ["token": token])
    }

    // MARK: - Plumbing

    private struct OverviewReply: Decodable { var overview: HostOverview }
    private struct UsageReply: Decodable { var supported: Bool; var reports: [UsageReport] }

    private struct TerminalsReply: Decodable { var terminals: [TerminalInfo] }
    private struct TerminalReply: Decodable { var terminal: TerminalInfo }
    private struct WorkspaceArgs: Encodable { var cwd: String; var workspaceId: String? }
    private struct CreateTerminalArgs: Encodable { var cwd: String; var workspaceId: String?; var rows: Int?; var cols: Int? }
    private struct AttachTerminalArgs: Encodable { var terminalId: String; var rows: Int?; var cols: Int? }
    private struct FileReply: Decodable { var kind: String; var mime: String; var size: Int; var base64: String }

    private struct CountReply: Decodable { var count: Int }
    private struct AgentsReply: Decodable { var agents: [AgentSummary] }
    private struct PingReply: Decodable { var rttMs: Int }
    private struct ProvidersReply: Decodable { var providers: [ProviderInfo] }
    private struct CreatedReply: Decodable { var agentId: String }
    private struct ConnectArgs: Encodable { var target: String; var clientId: String; var appVersion: String; var reconnect: Bool; var serverId: String? = nil }
    private struct ImageArgs: Encodable { var cwd: String; var path: String; var maxBytes: Int }
    private struct ImageReply: Decodable { var mime: String; var size: Int; var base64: String }
    private struct SizeReply: Decodable { var size: Int? }
    private struct AttemptArgs: Encodable { var slot: String; var target: String; var clientId: String; var appVersion: String; var reconnect: Bool; var serverId: String? }
    private struct SendArgs: Encodable {
        var agentId: String
        var text: String
        var behavior: String
        var messageId: String
        var images: [OutgoingImage]?
        var attachments: [String]?
        var legacyAutoSend: Bool
    }
    private struct WithdrawArgs: Encodable { var agentId: String; var messageId: String; var edit: Bool }
    private struct WorkspacesReply: Decodable { var workspaces: [WorkspaceOption] }
    private struct RespondArgs: Encodable {
        var agentId: String
        var requestId: String
        var behavior: String
        var actionId: String?
        var message: String?
        var answers: [String: String]?
        var forSession: Bool?
        var timeoutMs: Int?
    }
    private struct LabelArgs: Encodable { var agentId: String; var labels: [String: String] }
    private struct PinArgs: Encodable { var workspaceId: String; var pinned: Bool }

    private func perform(_ method: String, _ args: some Encodable) async throws {
        _ = try await raw(method, args)
    }

    private func request<T: Decodable>(_ method: String, _ args: some Encodable) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await raw(method, args))
    }

    private func raw(_ method: String, _ args: some Encodable) async throws -> Data {
        let json = String(decoding: try JSONEncoder().encode(args), as: UTF8.self)
        return try await withCheckedThrowingContinuation { continuation in
            runtime.queue.async {
                let id = self.nextRequest
                self.nextRequest += 1
                self.pending[id] = continuation
                self.runtime.call("call", on: "__paseo", [id, method, json])
            }
        }
    }
}

/// What the user decided about a pending permission.
public struct PermissionResponse: Sendable, Equatable {
    public var behavior: PermissionAction.Behavior
    public var actionId: String?
    /// Sent with a denial; the daemon's default is "Denied by user".
    public var message: String?
    /// Question answers by question header, sent as `updatedInput.answers`.
    public var answers: [String: String]?
    /// Allow with the provider's suggested permission rules, scoped to this session.
    public var forSession = false

    public init(behavior: PermissionAction.Behavior, actionId: String? = nil, message: String? = nil, answers: [String: String]? = nil, forSession: Bool = false) {
        self.behavior = behavior
        self.actionId = actionId
        self.message = message
        self.answers = answers
        self.forSession = forSession
    }
}
