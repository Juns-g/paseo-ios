import Foundation
import Network
import Observation
import os

/// One open conversation. Views observe only their own model, so a live batch for
/// one agent never invalidates the list or other conversations.
@Observable @MainActor
public final class TimelineModel {
    public let agentId: String
    public internal(set) var buffer: TimelineBuffer {
        didSet { folded = nil }
    }
    /// False while only cached rows are shown.
    public internal(set) var isLive = false
    public internal(set) var isLoadingOlder = false
    public internal(set) var error: String?

    @ObservationIgnored private var folded: (isOpen: Bool, items: [TimelineItem])?

    init(agentId: String, cached: TimelineBuffer?) {
        self.agentId = agentId
        buffer = cached ?? TimelineBuffer()
    }

    #if DEBUG
    /// Bench only: a detached model showing `rows`, never attached to the daemon.
    public static func bench(agentId: String, rows: [TimelineRow]) -> TimelineModel {
        let model = TimelineModel(agentId: agentId, cached: TimelineBuffer(epoch: "bench", rows: rows))
        model.isLive = true
        return model
    }

    /// Bench only: replaces or appends `row` (a growing reply).
    public func benchUpsert(_ row: TimelineRow) {
        buffer.upsert([row], epoch: buffer.epoch)
    }
    #endif

    /// The rows folded for display; recomputed only when the rows or the turn state change.
    public func items(isLatestTurnOpen: Bool) -> [TimelineItem] {
        if let folded, folded.isOpen == isLatestTurnOpen { return folded.items }
        let items = TimelineGrouping.items(buffer.rows, isLatestTurnOpen: isLatestTurnOpen)
        folded = (isLatestTurnOpen, items)
        return items
    }
}

/// Timings from bridge start (JSContext creation) to the first agent list.
public struct ColdStart: Sendable, Equatable {
    public var transport: String
    public var connectedMs: Int
    public var firstListMs: Int?
}

public struct LogEntry: Identifiable, Sendable, Equatable {
    public var id = UUID()
    public var date: Date
    public var level: String
    public var message: String
}

@Observable @MainActor
public final class AppStore {
    public enum Connection: Equatable {
        case idle, connecting, connected
        case disconnected(String?)
    }

    public private(set) var hosts: [HostConfig]
    /// The default host: new conversations start here, and Settings shows its connection.
    public private(set) var activeHostID: UUID?
    /// One live session per enabled host, each with its own connection.
    public private(set) var sessions: [UUID: HostSession] = [:]
    public private(set) var log: [LogEntry] = []
    /// When this phone last sent a message to each conversation (the transcript anchors only those).
    public private(set) var sentAt: [AgentRef: Date] = [:]
    /// Messages held on this phone for the end of each conversation's running turn.
    public private(set) var queues: [AgentRef: FollowUpQueue] = [:]
    /// Which pending approvals and questions still have a card to answer here.
    public private(set) var prompts = PromptTracker()
    /// Conversations last seen running, so the end of a turn can send the queue.
    @ObservationIgnored private var running: Set<AgentRef> = []
    public let appVersion: String

    /// When false, every call that would change the daemon throws instead.
    /// Off for automated (DEBUG) launches, so screenshots never touch real agents.
    public var allowsMutations = true
    /// Reconnect on return to the foreground and let the SDK retry dropped sockets.
    public var autoReconnect = true

    private static let logger = Logger(subsystem: AppIdentity.id, category: "store")

    @ObservationIgnored private let hostStore: HostStore
    /// Network changes: leaving Wi-Fi fails a LAN route over; coming back switches to it again.
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var hasLocalNetwork: Bool?

    public init(appVersion: String, hostStore: HostStore = HostStore()) {
        self.appVersion = appVersion
        self.hostStore = hostStore
        var hosts = hostStore.hosts
        if hosts.contains(where: \.isLegacy) {
            // Before multi-host only the active host was connected; keep it that way on the first
            // launch instead of connecting (and merging) every host ever added.
            let inUse = hostStore.activeHostID.flatMap { id in hosts.first { $0.id == id } }?.id ?? hosts.first?.id
            for index in hosts.indices { hosts[index].isEnabled = hosts[index].id == inUse }
            hostStore.hosts = hosts
        }
        self.hosts = hosts
        activeHostID = hostStore.activeHostID
        settleDefault()
    }

    /// The default is always an enabled host when there is one (else any host, else none).
    private func settleDefault() {
        if let id = activeHostID, enabledHosts.contains(where: { $0.id == id }) { return }
        setDefault(enabledHosts.first?.id ?? hosts.first?.id)
    }

    public var activeHost: HostConfig? { hosts.first { $0.id == activeHostID } }
    public var activeSession: HostSession? { activeHostID.flatMap { sessions[$0] } }
    public var enabledHosts: [HostConfig] { hosts.filter(\.isEnabled) }

    /// Enabled hosts' sessions in the order the hosts were added.
    public var enabledSessions: [HostSession] { enabledHosts.compactMap { sessions[$0.id] } }

    // The default host's state, for Settings and diagnostics.
    public var connection: Connection { activeSession?.connection ?? .idle }
    public var server: ServerInfo? { activeSession?.server }
    public var latencyMs: Int? { activeSession?.latencyMs }
    public var coldStart: ColdStart? { activeSession?.coldStart }

    /// Shows every enabled host's cached content, then connects them all, independently.
    public func start() {
        for host in enabledHosts where sessions[host.id] == nil { startSession(for: host) }
        watchNetwork()
    }

    private func watchNetwork() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let local = path.status == .satisfied && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.networkChanged(hasLocalNetwork: local) }
            }
        }
        monitor.start(queue: DispatchQueue(label: AppIdentity.scoped("path")))
        pathMonitor = monitor
    }

    private func networkChanged(hasLocalNetwork local: Bool) {
        // The first report is the network the app started on, which connect() already raced.
        defer { hasLocalNetwork = local }
        guard let previous = hasLocalNetwork, previous != local else { return }
        record("info", local ? "已连上局域网" : "已离开局域网")
        for session in sessions.values { session.networkChanged(hasLocalNetwork: local) }
    }

    private func startSession(for host: HostConfig) {
        let id = host.id
        let session = HostSession(host: host, context: .init(
            routes: { [weak self, hostStore] in
                self?.hosts.first { $0.id == id }.map(hostStore.routeTargets) ?? []
            },
            clientId: hostStore.clientId,
            appVersion: appVersion,
            autoReconnect: { [weak self] in self?.autoReconnect ?? true },
            allowsMutations: { [weak self] in self?.allowsMutations ?? false },
            record: { [weak self] level, message in self?.record(level, message) },
            agentsChanged: { [weak self] agents, removed in self?.agentsChanged(on: id, agents, removed: removed) },
            learnedServerId: { [weak self] serverId in self?.learn(serverId, for: id) }))
        sessions[id] = session
        session.setDevicePushToken(devicePushToken)
        session.start()
    }

    private func stopSession(_ id: UUID) {
        sessions.removeValue(forKey: id)?.stop()
    }

    // MARK: - Hosts

    public enum AddResult: Equatable, Sendable {
        case added(HostConfig)
        /// The target reaches a daemon already added: it became another route of that host.
        case routeAdded(HostConfig, HostRoute)

        /// "已为“mini”添加中继线路", or nil for a new host.
        public var message: String? {
            guard case .routeAdded(let host, let route) = self else { return nil }
            return "已为“\(host.name)”添加\(route.title)线路"
        }
    }

    /// Adds a host, or, when the target reaches a daemon already here (same `serverId`), another
    /// route of that host, as the official app keeps one host per daemon. An unreachable target
    /// is added as a new host; its identity is learned on its first connect.
    public func addHost(input: String, name: String) async throws -> AddResult {
        let target = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw BridgeError.runtime("请输入地址或配对链接") }
        let kind = HostConfig.kind(of: target)
        let identity: ServerInfo?
        do {
            identity = try await probe(target)
        } catch let error as BridgeError {
            if case .authentication = error { throw error }
            identity = nil
        } catch {
            identity = nil
        }
        switch HostMerge.decide(serverId: identity?.serverId, target: target, hosts: hosts, targetOf: hostStore.target(for:)) {
        case .alreadyAdded(let hostID):
            let name = hosts.first { $0.id == hostID }?.name ?? ""
            throw BridgeError.runtime("这条线路已经在“\(name)”里了")
        case .attach(let hostID):
            let route = HostRoute(kind: kind)
            try attach(route, target: target, to: hostID, serverId: identity?.serverId)
            guard let host = hosts.first(where: { $0.id == hostID }) else { throw BridgeError.runtime("主机已删除") }
            if !host.isEnabled { setEnabled(true, for: hostID) }
            return .routeAdded(host, route)
        case .create:
            let label = name.trimmingCharacters(in: .whitespaces)
            let id = UUID()
            let fallbackName = kind == .pairing ? "配对主机" : Self.directHostLabel(target, endpoint: identity?.endpoint)
            let host = HostConfig(id: id, name: label.isEmpty ? fallbackName : label,
                                  routes: [HostRoute(id: id, kind: kind)], serverId: identity?.serverId)
            try hostStore.setTarget(target, for: id)
            hosts.append(host)
            hostStore.hosts = hosts
            // A new host joins the others rather than replacing them; the first one becomes the default.
            if activeHostID == nil { setDefault(host.id) }
            startSession(for: host)
            return .added(host)
        }
    }

    /// Adds a route to this host (设置 › 主机). It must reach this host's daemon, so it is checked first.
    public func addRoute(input: String, to hostID: UUID) async throws -> HostRoute {
        let target = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw BridgeError.runtime("请输入地址或配对链接") }
        guard let host = hosts.first(where: { $0.id == hostID }) else { throw BridgeError.runtime("主机已删除") }
        let identity: ServerInfo
        do {
            identity = try await probe(target, serverId: host.serverId)
        } catch {
            throw BridgeError.runtime("无法通过这条线路连接，未添加：\(error.localizedDescription)")
        }
        switch HostMerge.decide(serverId: identity.serverId, target: target, hosts: hosts, targetOf: hostStore.target(for:)) {
        case .alreadyAdded(let other):
            throw BridgeError.runtime("这条线路已经在“\(hosts.first { $0.id == other }?.name ?? "")”里了")
        case .attach(let other) where other != hostID:
            throw BridgeError.runtime("这条线路连到的是“\(hosts.first { $0.id == other }?.name ?? "")”的守护进程")
        case .create where host.serverId != nil && identity.serverId != nil:
            throw BridgeError.runtime("这条线路连到的不是“\(host.name)”的守护进程")
        case .attach, .create:
            let route = HostRoute(kind: HostConfig.kind(of: target))
            try attach(route, target: target, to: hostID, serverId: identity.serverId)
            return route
        }
    }

    public func removeRoute(_ routeID: UUID, from hostID: UUID) {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }), hosts[index].routes.count > 1 else { return }
        hosts[index].routes.removeAll { $0.id == routeID }
        if hosts[index].pinnedRouteID == routeID { hosts[index].pinnedRouteID = nil }
        hostStore.hosts = hosts
        hostStore.removeTarget(for: routeID)
        sessions[hostID]?.update(hosts[index])
    }

    /// Fixes one route for a host (nil: 自动, race them all with LAN preferred). Switches at once.
    public func setPinnedRoute(_ routeID: UUID?, for hostID: UUID) {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }) else { return }
        guard routeID == nil || hosts[index].routes.contains(where: { $0.id == routeID }) else { return }
        hosts[index].pinnedRouteID = routeID
        hostStore.hosts = hosts
        sessions[hostID]?.update(hosts[index])
    }

    /// What a route is (局域网 / Tailscale / 中继), from its kind and Keychain address.
    public func routeLabel(_ route: HostRoute) -> RouteLabel {
        if let cached = routeLabels[route.id] { return cached }
        let label = RouteLabel(kind: route.kind, target: route.kind == .direct ? hostStore.target(for: route.id) : nil)
        routeLabels[route.id] = label
        return label
    }

    /// Route labels need a Keychain read; a route's address never changes, so once is enough.
    @ObservationIgnored private var routeLabels: [UUID: RouteLabel] = [:]

    // MARK: - Push

    /// This device's push tokens (the APNs device token; Live Activity tokens are per host, see
    /// `HostSession.registerPushToken`). Every enabled host gets them on each connect.
    public private(set) var devicePushToken: String?

    public func setDevicePushToken(_ token: String?) {
        guard token != devicePushToken else { return }
        devicePushToken = token
        for session in sessions.values { session.setDevicePushToken(token) }
    }

    /// The host whose daemon has this `serverId`, for a tapped notification.
    public func hostID(forServerId serverId: String) -> UUID? {
        hosts.first { $0.serverId == serverId }?.id
            ?? sessions.values.first { $0.server?.serverId == serverId }?.id
    }

    /// Agents changed on a host (after the store's own bookkeeping): the Live Activities follow them.
    @ObservationIgnored public var onAgentsChanged: ((_ agents: [AgentSummary]) -> Void)?
    /// A prompt left this device for a conversation (sent, steered or a new conversation).
    @ObservationIgnored public var onPromptSent: ((_ ref: AgentRef) -> Void)?

    private func attach(_ route: HostRoute, target: String, to hostID: UUID, serverId: String?) throws {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }) else { throw BridgeError.runtime("主机已删除") }
        try hostStore.setTarget(target, for: route.id)
        hosts[index].routes.append(route)
        if hosts[index].serverId == nil { hosts[index].serverId = serverId }
        hostStore.hosts = hosts
        record("info", "\(hosts[index].name)：添加了\(route.title)线路")
        sessions[hostID]?.update(hosts[index])
    }

    /// The daemon's identity, first seen when this host connected (hosts saved before routes).
    private func learn(_ serverId: String, for hostID: UUID) {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }), hosts[index].serverId == nil else { return }
        hosts[index].serverId = serverId
        hostStore.hosts = hosts
        sessions[hostID]?.update(hosts[index])
        if let other = hosts.first(where: { $0.id != hostID && $0.serverId == serverId }) {
            record("warn", "“\(hosts[index].name)”和“\(other.name)”是同一台守护进程；可删除其中一个，再把它的地址作为线路添加到另一个")
        }
    }

    /// Which daemon a target reaches, on a short-lived runtime of its own.
    private func probe(_ target: String, serverId: String? = nil) async throws -> ServerInfo {
        let bridge = PaseoBridge(onEvent: { _ in })
        try await bridge.start()
        do {
            let info = try await bridge.probe(target: target, clientId: ProbeIdentity.clientId(for: hostStore.clientId),
                                              appVersion: appVersion, serverId: serverId)
            await bridge.shutdown()
            return info
        } catch {
            await bridge.shutdown()
            throw error
        }
    }

    private static func directHostLabel(_ target: String, endpoint: String?) -> String {
        let source = endpoint ?? (target.contains("://") ? target : "ws://\(target)")
        guard let url = URLComponents(string: source), let host = url.host, !host.isEmpty else { return "直连主机" }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    public func removeHost(_ id: UUID) {
        // No final save: the cache is about to go, and the removal is queued after any pending write.
        sessions.removeValue(forKey: id)?.stop(persisting: false)
        for route in hosts.first(where: { $0.id == id })?.routes ?? [] { hostStore.removeTarget(for: route.id) }
        hostStore.removeTarget(for: id)
        DiskCache(hostID: id).removeAll()
        LocalLists.remove(for: id)
        SeenAttention.remove(for: id)
        queues = queues.filter { $0.key.hostID != id }
        hosts.removeAll { $0.id == id }
        hostStore.hosts = hosts
        settleDefault()
    }

    /// Makes a host the default (enabling and connecting it if needed).
    public func select(_ id: UUID) {
        guard hosts.contains(where: { $0.id == id }) else { return }
        setDefault(id)
        if hosts.first(where: { $0.id == id })?.isEnabled == false {
            setEnabled(true, for: id)
        } else {
            sessions[id]?.reconnectIfNeeded()
        }
    }

    /// Disabled hosts disconnect and leave the list; their cache and device-only lists stay.
    public func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        hosts[index].isEnabled = enabled
        hostStore.hosts = hosts
        if enabled {
            if sessions[id] == nil { startSession(for: hosts[index]) }
        } else {
            stopSession(id)
        }
        settleDefault()
    }

    /// Single-host switching: show only this host (the others disconnect but keep their caches).
    public func switchTo(_ id: UUID) {
        guard hosts.contains(where: { $0.id == id }) else { return }
        setEnabled(true, for: id)
        setDefault(id)
        for host in hosts where host.id != id && host.isEnabled { setEnabled(false, for: host.id) }
    }

    /// Every host connected at once, their conversations in one list.
    public func enableAll() {
        for host in hosts where !host.isEnabled { setEnabled(true, for: host.id) }
    }

    /// Hosts merged from iCloud (`CloudSync`): added ones connect if enabled, changed ones update their
    /// session, removed ones disconnect and drop this device's cache. Their Keychain targets arrive (or
    /// were removed) through iCloud Keychain, so none are touched here.
    public func adoptSyncedHosts(_ incoming: [HostConfig]) {
        let kept = Set(incoming.map(\.id))
        for host in hosts where !kept.contains(host.id) {
            sessions.removeValue(forKey: host.id)?.stop(persisting: false)
            DiskCache(hostID: host.id).removeAll()
            LocalLists.remove(for: host.id)
            SeenAttention.remove(for: host.id)
            queues = queues.filter { $0.key.hostID != host.id }
        }
        hosts = incoming
        hostStore.hosts = hosts
        for host in hosts {
            if !host.isEnabled {
                stopSession(host.id)
            } else if let session = sessions[host.id] {
                session.update(host)
            } else {
                startSession(for: host)
            }
        }
        record("info", "已从 iCloud 同步主机")
        settleDefault()
    }

    private func setDefault(_ id: UUID?) {
        activeHostID = id
        hostStore.activeHostID = id
    }

    // MARK: - Connection

    /// Call when the app returns to the foreground.
    public func didBecomeActive() {
        if autoReconnect { reconnectIfNeeded() }
        // Home again: a host on its relay route switches back to LAN if it answers.
        for session in sessions.values { session.upgradeRoute() }
    }

    public func reconnectIfNeeded() {
        for session in sessions.values { session.reconnectIfNeeded() }
    }

    /// Call when the app goes to the background.
    public func persist() {
        for session in sessions.values {
            session.persist()
            // A notification answer keeps its connect: it holds a background task for it.
            if answersInFlight == 0 { session.suspendAttempts() }
        }
    }

    /// Notification answers under way (`answer(_:to:of:…)`).
    @ObservationIgnored var answersInFlight = 0

    /// Pull to refresh: every host at once; a slow one doesn't hold up the others.
    public func refresh() async {
        await withTaskGroup(of: Void.self) { group in
            for session in sessions.values { group.addTask { await session.refresh() } }
        }
    }

    public func measureLatency() async {
        await activeSession?.measureLatency()
    }

    private func record(_ level: String, _ message: String) {
        // Counts, timings and states only — never conversation content.
        Self.logger.notice("\(level, privacy: .public): \(message, privacy: .public)")
        log.append(LogEntry(date: .now, level: level, message: message))
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    // MARK: - The merged list

    /// More than one host is shown, so rows say which one they are on.
    public var showsHostBadges: Bool { enabledSessions.count > 1 }

    /// Short per-host labels for list rows ("mini", "Laptop").
    public var hostBadges: [UUID: String] {
        HostBadges.labels(for: enabledHosts.map { ($0.id, $0.name) })
    }

    public var hostNames: [UUID: String] {
        Dictionary(enabledHosts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// Live, unarchived conversations from every enabled host, each carrying its host id.
    public var allAgents: [AgentSummary] { enabledSessions.flatMap { $0.agents.values } }

    /// Who started whom, among the loaded conversations of every enabled host (build once per view update).
    public var subAgents: SubAgentFamily { SubAgentFamily(allAgents) }

    /// What each row of the plain list holds (sub-agents, and the rest of its workspace), hidden
    /// conversations left out as the list leaves them, for a conversation's list of what it holds.
    public var folded: SubAgentFamily {
        let hidden = hiddenKeys
        return ListArrangement.family(allAgents, options: ListOptions(hiddenAgents: hidden.agents, hiddenProjects: hidden.projects))
    }

    /// Archived conversations shown for pinned workspaces with nothing live listed (see `HostSession.pinnedStandIns`).
    public var pinnedStandIns: [AgentSummary] { enabledSessions.flatMap(\.pinnedStandIns) }

    /// Archived conversations from the hosts that have loaded them; nil until one has.
    public var archivedAgents: [AgentSummary]? {
        let loaded = enabledSessions.compactMap(\.archived)
        return loaded.isEmpty ? nil : loaded.flatMap { $0 }
    }

    /// Pins of every enabled host, keyed by `AgentSummary.pinKey`.
    public var pinKeys: [String: Double] {
        var keys: [String: Double] = [:]
        for session in enabledSessions {
            for (workspaceId, at) in session.pinnedAt { keys[HostScope.key(workspaceId, on: session.id)] = at }
        }
        return keys
    }

    /// Hidden conversations and projects (each host's own device-only list), as scoped keys.
    public var hiddenKeys: (agents: Set<String>, projects: Set<String>) {
        var agents = Set<String>(), projects = Set<String>()
        for session in enabledSessions {
            agents.formUnion(session.local.hiddenAgents.keys.map { HostScope.key($0, on: session.id) })
            projects.formUnion(session.local.hiddenProjects.keys.map { HostScope.key($0, on: session.id) })
        }
        return (agents, projects)
    }

    /// Collapsed sections are a list preference; they live with the default host's lists.
    public var collapsedSections: Set<String> { activeSession?.local.collapsedSections ?? [] }

    // MARK: - Routing

    /// The session that owns this conversation, or an error naming why it can't be reached.
    public func route(_ ref: AgentRef) throws -> HostSession {
        guard let session = sessions[ref.hostID] else {
            let name = hosts.first { $0.id == ref.hostID }?.name
            throw BridgeError.runtime(name.map { "主机“\($0)”已停用" } ?? "这个会话所在的主机已移除")
        }
        return session
    }

    public func route(_ agent: AgentSummary) throws -> HostSession {
        guard let ref = agent.ref else { throw BridgeError.runtime("不知道这个会话在哪台主机上") }
        return try route(ref)
    }

    public func session(for agent: AgentSummary) -> HostSession? { try? route(agent) }

    public func agent(_ ref: AgentRef) -> AgentSummary? {
        guard let session = sessions[ref.hostID] else { return nil }
        return session.agents[ref.agentId] ?? session.archived?.first { $0.id == ref.agentId }
            ?? session.pinnedArchived[ref.agentId] ?? session.agentDetails[ref.agentId]
    }

    /// The live agent on any enabled host (DEBUG launch arguments name agents by id alone).
    public func ref(forAgentId id: String) -> AgentRef? {
        enabledSessions.first { $0.agents[id] != nil }.map { AgentRef(hostID: $0.id, agentId: id) }
    }

    public func canMarkUnread(_ agent: AgentSummary) -> Bool { session(for: agent)?.canMarkUnread(agent) ?? false }
    public func isPinned(_ agent: AgentSummary) -> Bool { session(for: agent)?.isPinned(agent) ?? false }
    public func canPin(_ agent: AgentSummary) -> Bool { session(for: agent)?.server?.canPin == true }

    public func loadArchived() async {
        await withTaskGroup(of: Void.self) { group in
            for session in enabledSessions { group.addTask { await session.loadArchived() } }
        }
    }

    // MARK: - Device-only lists

    public func hide(_ agent: AgentSummary) {
        session(for: agent)?.updateLocal { $0.hiddenAgents[agent.id] = agent.displayTitle }
    }

    /// By id, so conversations that left the list (archived, deleted) can be shown again too.
    public func unhideAgent(_ id: String, on hostID: UUID) {
        sessions[hostID]?.updateLocal { $0.hiddenAgents[id] = nil }
    }

    public func setHidden(_ hidden: Bool, projectKey: String, name: String, on hostID: UUID) {
        sessions[hostID]?.updateLocal { if hidden { $0.hiddenProjects[projectKey] = name } else { $0.hiddenProjects[projectKey] = nil } }
    }

    public func setCollapsed(_ collapsed: Bool, section id: String) {
        activeSession?.updateLocal { if collapsed { $0.collapsedSections.insert(id) } else { $0.collapsedSections.remove(id) } }
    }

    // MARK: - Conversations

    public func timeline(for ref: AgentRef) -> TimelineModel? { sessions[ref.hostID]?.timeline(for: ref.agentId) }
    public func open(_ ref: AgentRef) async { await sessions[ref.hostID]?.open(ref.agentId) }
    public func close(_ ref: AgentRef) { sessions[ref.hostID]?.close(ref.agentId) }
    public func loadOlder(_ ref: AgentRef) async { await sessions[ref.hostID]?.loadOlder(ref.agentId) }

    // MARK: - New conversation (on a chosen host)

    /// Reads only: an image a conversation shows, from its own host.
    public func readImage(on hostID: UUID, cwd: String, path: String) async throws -> Data {
        try await route(hostID).readImage(cwd: cwd, path: path)
    }

    public func fileSize(on hostID: UUID, cwd: String, path: String) async -> Int? {
        await sessions[hostID]?.fileSize(cwd: cwd, path: path)
    }

    public func launchOptions(on hostID: UUID) async throws -> LaunchOptions {
        try await route(hostID).launchOptions()
    }

    public func providers(on hostID: UUID, cwd: String?) async throws -> [ProviderInfo] {
        try await route(hostID).providers(cwd: cwd)
    }

    public func createConversation(_ launch: LaunchRequest, on hostID: UUID) async throws -> AgentRef {
        let ref = AgentRef(hostID: hostID, agentId: try await route(hostID).createConversation(launch))
        onPromptSent?(ref)
        return ref
    }

    /// The host offers joining a workspace or starting in a worktree (`workspaceMultiplicity`).
    public func canChooseWorkspace(on hostID: UUID) -> Bool { sessions[hostID]?.server?.canWorkspaces == true }

    public func workspaceChoices(on hostID: UUID, projectId: String) async throws -> [WorkspaceOption] {
        try await route(hostID).workspaceChoices(projectId: projectId)
    }

    public func worktreeOptions(on hostID: UUID, cwd: String) async throws -> WorktreeOptions {
        try await route(hostID).worktreeOptions(cwd: cwd)
    }

    /// Read only: the conversation's checkout and its changes.
    public func checkoutStatus(of ref: AgentRef, cwd: String) async throws -> CheckoutStatus {
        try await route(ref).checkoutStatus(cwd: cwd)
    }

    public func checkoutDiff(of ref: AgentRef, cwd: String, mode: DiffMode) async throws -> CheckoutDiff {
        try await route(ref).checkoutDiff(cwd: cwd, mode: mode)
    }

    private func route(_ hostID: UUID) throws -> HostSession {
        guard let session = sessions[hostID] else { throw BridgeError.runtime("这台主机未启用") }
        return session
    }

    // MARK: - Actions, each on the conversation's own host

    @discardableResult
    private func send(_ text: String, to ref: AgentRef, behavior: SendBehavior, messageId: String,
                      images: [OutgoingImage] = [], attachments: [String] = [],
                      legacyAutoSend: Bool = false) async throws -> SubmitResult {
        let session = try route(ref)
        let admission = try await session.send(text, to: ref.agentId, behavior: behavior, messageId: messageId,
                                               images: images, attachments: attachments, legacyAutoSend: legacyAutoSend)
        if admission.queued { return .queued }
        if behavior != .queue {
            sentAt[ref] = .now
            onPromptSent?(ref)
        }
        return behavior == .interrupt ? .sent : .accepted
    }

    // MARK: - Sending while a turn runs

    public enum SubmitResult: Sendable {
        case sent
        /// The host acknowledged the message. For a steer it may have started a new turn.
        case accepted
        case queued
    }

    public func submit(_ text: String, to ref: AgentRef, behavior: SendBehavior, alternate: Bool = false,
                       images: [OutgoingImage] = [], messageId: String = UUID().uuidString) async throws -> SubmitResult {
        try await submit(text, to: ref, decision: decide(ref, behavior: behavior, alternate: alternate),
                         images: images, messageId: messageId)
    }

    /// Retries reuse the initial behavior and message ID, including the choice of local or server queue.
    public func decide(_ ref: AgentRef, behavior: SendBehavior, alternate: Bool = false) -> SendBehavior.Decision {
        let agent = agent(ref)
        let decision = behavior.decide(isRunning: agent?.isRunning ?? false,
                                       hasPendingPermission: !(agent?.pendingPermissions.isEmpty ?? true), alternate: alternate)
        if decision == .queue, sessions[ref.hostID]?.server?.hasServerQueue == true { return .serverQueue }
        return decision
    }

    public func submit(_ text: String, to ref: AgentRef, decision: SendBehavior.Decision,
                       images: [OutgoingImage] = [], attachments: [String] = [], messageId: String) async throws -> SubmitResult {
        switch decision {
        case .serverQueue:
            guard try route(ref).server?.canEnqueue == true else {
                throw BridgeError.runtime("此主机当前不支持将用户消息加入服务端队列")
            }
            return try await send(text, to: ref, behavior: .queue, messageId: messageId, images: images, attachments: attachments)
        case .queue where !images.isEmpty || !attachments.isEmpty:
            return try await send(text, to: ref, behavior: .steer, messageId: messageId, images: images, attachments: attachments)
        case .queue:
            guard allowsMutations else { throw BridgeError.readOnly(action: "queue") }
            if queues[ref]?.items.contains(where: { $0.id == messageId }) != true {
                queues[ref, default: FollowUpQueue()].enqueue(text, id: messageId)
            }
            // A saved decision may outlive a host upgrade. Preserve the local message for review.
            if sessions[ref.hostID]?.server?.hasServerQueue == true { queues[ref]?.pause() }
            if agent(ref)?.isRunning == false { drain(ref) }
            return .queued
        case .send(let steer):
            return try await send(text, to: ref, behavior: steer ? .steer : .interrupt, messageId: messageId,
                                  images: images, attachments: attachments)
        }
    }

    public func withdrawServerQueue(_ id: String, of ref: AgentRef, edit: Bool) async throws -> QueuedDraft {
        try await route(ref).withdrawQueue(agentId: ref.agentId, messageId: id, edit: edit)
    }

    public func promoteServerQueue(_ id: String, of ref: AgentRef, interrupt: Bool) async throws -> SubmitResult {
        let result = try await route(ref).promoteQueue(agentId: ref.agentId, messageId: id, behavior: interrupt ? .interrupt : .steer)
        if result.queued { return .queued }
        sentAt[ref] = .now
        onPromptSent?(ref)
        return .accepted
    }

    /// Takes a queued message back into the composer.
    public func editQueued(_ id: String, of ref: AgentRef) -> String? {
        let text = queues[ref]?.remove(id)?.text
        tidyQueue(ref)
        return text
    }

    public func removeQueued(_ id: String, of ref: AgentRef) {
        queues[ref]?.remove(id)
        tidyQueue(ref)
    }

    /// "立即引导": sends one queued message into the running turn (or starts one) now.
    public func sendQueuedNow(_ id: String, of ref: AgentRef) async throws -> SubmitResult {
        guard let message = queues[ref]?.take(id) else { throw BridgeError.runtime("该消息已离开本机队列") }
        do {
            let result = try await send(message.text, to: ref, behavior: .steer, messageId: message.id)
            queues[ref]?.delivered(message.id)
            tidyQueue(ref)
            return result
        } catch {
            queues[ref]?.failed(message.id, error: error.localizedDescription)
            throw error
        }
    }

    /// 继续 / 重试 after a stop or a failure.
    public func resumeQueue(_ ref: AgentRef) {
        queues[ref]?.resume()
        drain(ref)
    }

    /// Sends the oldest queued message when the conversation is idle with nothing to answer. As in
    /// the official app it steers, so a turn the agent starts on its own in that moment absorbs it,
    /// and its id is the daemon's message id, so a retry never sends it twice.
    private func drain(_ ref: AgentRef) {
        guard let session = sessions[ref.hostID], session.server?.hasServerQueue != true,
              let agent = agent(ref), !agent.isArchived,
              let message = queues[ref]?.takeNext(isRunning: agent.isRunning, hasPendingPermission: !agent.pendingPermissions.isEmpty)
        else { return }
        Task {
            do {
                try await send(message.text, to: ref, behavior: .steer, messageId: message.id, legacyAutoSend: true)
                queues[ref]?.delivered(message.id)
                tidyQueue(ref)
            } catch {
                queues[ref]?.failed(message.id, error: error.localizedDescription)
                record("warn", "排队的消息未能发送：\(error.localizedDescription)")
            }
        }
    }

    private func tidyQueue(_ ref: AgentRef) {
        if queues[ref]?.isEmpty == true { queues[ref] = nil }
    }

    /// A host's agents changed: refresh their cards and send queues whose turn just ended.
    private func agentsChanged(on hostID: UUID, _ agents: [AgentSummary], removed: [String]) {
        for agent in agents {
            guard let ref = agent.ref else { continue }
            prompts.observe(ref, pending: agent.pendingPermissions)
            let wasRunning = running.contains(ref)
            if agent.isRunning { running.insert(ref) } else { running.remove(ref) }
            if wasRunning, !agent.isRunning, queues[ref] != nil { drain(ref) }
        }
        for id in removed {
            let ref = AgentRef(hostID: hostID, agentId: id)
            prompts.observe(ref, pending: [])
            running.remove(ref)
        }
        onAgentsChanged?(agents)
    }

    #if DEBUG
    /// The simulated-send screenshot: anchors like a real send, sends nothing.
    public func markSentForScreenshot(_ ref: AgentRef) { sentAt[ref] = .now }

    /// The queue screenshot: two local sample messages, paused so nothing is ever sent.
    public func seedQueueForScreenshot(_ ref: AgentRef) {
        var queue = FollowUpQueue()
        queue.enqueue("示例：回合结束后再跑一遍测试")
        queue.enqueue("示例：然后把结果整理成一段说明，列出改动的文件")
        queue.pause()
        queues[ref] = queue
    }
    #endif

    public func rewind(_ ref: AgentRef, to messageId: String, mode: RewindMode) async throws {
        try await route(ref).rewind(ref.agentId, to: messageId, mode: mode)
    }

    /// Text handed to a conversation's composer (编辑后重发, or a prompt restored after a rewind); the
    /// composer applies each request once, by id.
    public private(set) var composerFills: [AgentRef: ComposerFill] = [:]

    public func fillComposer(_ ref: AgentRef, text: String, reason: ComposerFill.Reason) {
        composerFills[ref] = ComposerFill(text: text, reason: reason)
    }

    /// The composer took it.
    public func consumeComposerFill(_ ref: AgentRef, id: UUID) {
        if composerFills[ref]?.id == id { composerFills[ref] = nil }
    }

    /// Stopping a turn also holds its queue: the next message waits for 继续.
    public func cancel(_ ref: AgentRef) async throws {
        let session = try route(ref)
        queues[ref]?.pause()
        try await session.cancel(ref.agentId)
    }

    /// Once answered, that card hides (the next request shows) even before the daemon drops it.
    public func respond(to request: PermissionRequest, of ref: AgentRef, _ response: PermissionResponse) async throws {
        let token = prompts.token(for: request.id, of: ref)
        try await route(ref).respond(to: request, of: ref.agentId, response)
        if let token { prompts.markAnswered(request.id, of: ref, token: token) }
    }

    /// A notification's answer: by id (listed on this connection or not), with a bounded wait for the daemon.
    func respond(requestId: String, of ref: AgentRef, _ response: PermissionResponse, timeoutMs: Int) async throws {
        let token = prompts.token(for: requestId, of: ref)
        try await route(ref).respond(requestId: requestId, of: ref.agentId, response, timeoutMs: timeoutMs)
        if let token { prompts.markAnswered(requestId, of: ref, token: token) }
    }

    /// The pending requests still to answer here, and each card's identity (a reused id gets a fresh card).
    public func openPrompts(for agent: AgentSummary) -> [(request: PermissionRequest, token: String)] {
        guard let ref = agent.ref else { return agent.pendingPermissions.map { ($0, $0.id) } }
        return prompts.visible(agent.pendingPermissions, of: ref).map { request in
            (request, prompts.token(for: request.id, of: ref).map { "\(request.id)#\($0)" } ?? request.id)
        }
    }

    public var folderPresentationAgents: [AgentSummary] {
        enabledSessions.flatMap { session in
            let loaded = Array(session.agents.values) + (session.archived ?? []) +
                session.pinnedArchived.values.filter(session.isPinned) + Array(session.agentDetails.values)
            var ids: Set<String> = []
            return loaded.filter { ids.insert($0.id).inserted }
        }
    }

    public func canEditFolder(of agent: AgentSummary) -> Bool {
        agent.folderProject != nil && session(for: agent)?.canWriteFolders == true
    }

    public func canEditFolder(_ key: AgentFolderKey) -> Bool {
        key.hostID.flatMap { sessions[$0] }?.canWriteFolders == true
    }

    public func isFolderCollapsed(_ key: AgentFolderKey) -> Bool {
        key.hostID.flatMap { sessions[$0] }?.local.collapsedSections.contains(key.id) == true
    }

    public func setFolderCollapsed(_ collapsed: Bool, _ key: AgentFolderKey) {
        key.hostID.flatMap { sessions[$0] }?.updateLocal {
            if collapsed { $0.collapsedSections.insert(key.id) } else { $0.collapsedSections.remove(key.id) }
        }
    }

    public func folderChoices(for agent: AgentSummary) async throws -> [AgentFolderGroup] {
        try await route(agent).folderChoices(for: agent)
    }

    public func move(_ agent: AgentSummary, to destination: AgentFolderDestination) async throws {
        try await route(agent).move(agent, to: destination)
    }

    public func editFolder(_ key: AgentFolderKey, _ edit: AgentFolderEdit) async throws {
        guard let hostID = key.hostID, let session = sessions[hostID] else {
            throw BridgeError.runtime("文件夹所属主机不可用")
        }
        try await session.editFolder(key, edit)
    }

    public func archive(_ agent: AgentSummary) async throws { try await route(agent).archive(agent) }
    public func unarchive(_ agent: AgentSummary) async throws { try await route(agent).unarchive(agent) }
    public func delete(_ agent: AgentSummary) async throws { try await route(agent).delete(agent) }
    public func rename(_ agent: AgentSummary, to name: String) async throws { try await route(agent).rename(agent, to: name) }
    public func addLabels(_ labels: [String: String], to agent: AgentSummary) async throws { try await route(agent).addLabels(labels, to: agent) }
    public func setPinned(_ pinned: Bool, _ agent: AgentSummary) async throws { try await route(agent).setPinned(pinned, agent) }
    public func markRead(_ agent: AgentSummary) async throws { try await route(agent).markRead(agent) }
    public func markUnread(_ agent: AgentSummary) async throws { try await route(agent).markUnread(agent) }

    public func set(_ setting: PaseoBridge.AgentSetting, to id: String, for agent: AgentSummary) async throws {
        try await route(agent).set(setting, to: id, for: agent)
    }

    #if DEBUG
    /// Tests: a session fed by hand, never connected.
    func addTestSession(_ host: HostConfig) -> HostSession {
        hosts.append(host)
        let session = HostSession(host: host, context: .init(
            routes: { [] }, clientId: "test", appVersion: appVersion, autoReconnect: { false },
            allowsMutations: { false }, record: { _, _ in },
            agentsChanged: { [weak self] agents, removed in self?.agentsChanged(on: host.id, agents, removed: removed) }))
        sessions[host.id] = session
        return session
    }
    #endif
}

/// Per-host lists that live only on this device: hidden conversations and projects
/// (with names, for the manager in settings) and collapsed list sections.
public struct LocalLists: Codable, Equatable, Sendable {
    public var hiddenAgents: [String: String] = [:]
    public var hiddenProjects: [String: String] = [:]
    public var collapsedSections: Set<String> = []

    static func load(for hostID: UUID?) -> LocalLists {
        guard let hostID, let data = UserDefaults.standard.data(forKey: key(hostID)),
              let lists = try? JSONDecoder().decode(LocalLists.self, from: data) else { return LocalLists() }
        return lists
    }

    func save(for hostID: UUID?) {
        guard let hostID else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(hostID))
    }

    static func remove(for hostID: UUID) {
        UserDefaults.standard.removeObject(forKey: key(hostID))
    }

    private static func key(_ hostID: UUID) -> String { "paseo.local.\(hostID.uuidString)" }
}
