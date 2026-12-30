import Foundation

/// One host's live state: its own JavaScriptCore bridge (one SDK client, as the official app's
/// host runtime keeps one client per host), agent list, pins, cache, device-only lists and open
/// timelines. Hosts connect independently, so a slow relay or an offline Mac never holds up the others.
@Observable @MainActor
public final class HostSession {
    public typealias Connection = AppStore.Connection

    public private(set) var host: HostConfig
    public private(set) var connection: Connection = .idle {
        didSet { if connection != oldValue { updatePresence() } }
    }
    /// The connection as screens show it: drops shorter than `ConnectionPresence.grace` don't show.
    public private(set) var presence = ConnectionPresence()
    @ObservationIgnored private var presenceTask: Task<Void, Never>?
    /// The agent list came from the daemon on this connection (not only from the disk cache), so
    /// pending permissions are current and answerable.
    public private(set) var agentsAreLive = false
    public private(set) var server: ServerInfo?
    public private(set) var providerChildren: [String: ProviderChildren] = [:]
    private var providerChildRevisions: [ProviderChildRef: Int] = [:]
    private var providerParentRevisions: [String: Int] = [:]
    public private(set) var providerBases: [String: String] = [:] {
        didSet { listRevision &+= 1 }
    }
    public private(set) var serverQueues: [String: ServerQueue] = [:]
    /// Live, unarchived agents, stamped with this host's id.
    public private(set) var agents: [String: AgentSummary] = [:] {
        didSet { listRevision &+= 1 }
    }
    /// Exact-ID detail for open conversations outside the loaded directory pages.
    private(set) var agentDetails: [String: AgentSummary] = [:] {
        didSet { listRevision &+= 1 }
    }
    private var folderWriteInProgress = false
    /// workspaceId → pinnedAt (ms) for pinned workspaces.
    public private(set) var pinnedAt: [String: Double] = [:] {
        didSet { listRevision &+= 1 }
    }
    /// Archived agents, fetched on demand; nil until loaded.
    public private(set) var archived: [AgentSummary]? {
        didSet { listRevision &+= 1 }
    }
    /// Archived conversations standing in for pinned workspaces with nothing live listed, by id.
    public private(set) var pinnedArchived: [String: AgentSummary] = [:] {
        didSet { listRevision &+= 1 }
    }
    public private(set) var coldStart: ColdStart?
    public private(set) var latencyMs: Int?
    public private(set) var local: LocalLists
    private(set) var hiddenForList: ListHidden {
        didSet { listRevision &+= 1 }
    }
    struct ListHidden: Equatable {
        let agents: Set<String>
        let projects: Set<String>

        init(_ local: LocalLists) {
            agents = Set(local.hiddenAgents.keys)
            projects = Set(local.hiddenProjects.keys)
        }
    }
    @ObservationIgnored let listIdentity = UUID()
    @ObservationIgnored private(set) var listRevision = 0
    /// The route the live connection uses (nil while not connected).
    public private(set) var activeRouteID: UUID?
    /// What the last attempt on each route found, for 设置 › 主机.
    public private(set) var routeStatus: [UUID: RouteStatus] = [:]
    /// The device push token's registration with this host (设置 › 通知).
    public private(set) var pushStatus: PushRegistrationStatus = .noToken

    public enum RouteStatus: Equatable, Sendable {
        case connecting
        /// Connected (or did, on the last try), in this many ms.
        case reachable(connectMs: Int?)
        case unreachable(String)
    }

    @ObservationIgnored private let context: Context
    @ObservationIgnored private var bridgeReady: Task<PaseoBridge, Error>?
    @ObservationIgnored private var bridgeStartedAt: ContinuousClock.Instant?
    @ObservationIgnored private let cache: DiskCache
    @ObservationIgnored private var timelines: [String: TimelineModel] = [:]
    @ObservationIgnored private var openAgents: Set<String> = []
    /// Terminals on screen, by id; re-attached (with a restore) after every reconnect or route switch.
    @ObservationIgnored private var terminalConnections: [String: TerminalConnection] = [:]
    /// The started bridge, for keystrokes: they must leave in order, so no Task hop per key.
    @ObservationIgnored private var startedBridge: PaseoBridge?
    @ObservationIgnored private var devicePushToken: String?
    /// Live Activity tokens of this host's conversations, re-registered on every connect.
    @ObservationIgnored private var activityPushTokens: Set<String> = []
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    /// A connect (race, adopt, attach) is under way. Only one runs per host at a time: another request
    /// joins it instead of starting a second set of sockets with the same client id.
    @ObservationIgnored private(set) var connectInFlight = false
    /// Until the new route is adopted, status events still come from the client being replaced (its SDK
    /// may be reconnecting on its own); they must not flip `connection` and trigger yet another connect.
    @ObservationIgnored private var replacingClient = false
    /// Connects started on this session (tests, and the notification-answer log).
    @ObservationIgnored public private(set) var connectStarts = 0
    /// Set by `stop()`; a stopped session never connects again (a new one replaces it).
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Cached rows do not drive permissions or turn completion until a live event confirms them.
    @ObservationIgnored private var unconfirmedCachedIDs: Set<String> = []
    /// When each open conversation asked for its tail, for the open-time log line.
    @ObservationIgnored private var openStartedAt: [String: ContinuousClock.Instant] = [:]
    /// Finished conversations opened here; they show as seen while the daemon's clear is on its way.
    @ObservationIgnored private var seen: SeenAttention
    /// Agents whose attention clear is in flight (one at a time each).
    @ObservationIgnored private var clearing: Set<String> = []
    /// Switching back to a preferred route (LAN), while connected on another.
    @ObservationIgnored private var upgradeTask: Task<Void, Never>?
    /// Racing every route after the live one dropped.
    @ObservationIgnored private var failoverTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retryDelay = 1
    @ObservationIgnored private var suspended = false
    @ObservationIgnored private var directoryTask: Task<Void, Never>?
    @ObservationIgnored private var directoryEpoch = 0
    public private(set) var isRetrying = false
    /// Bumped by each connect, so an older race can't adopt over a newer one.
    @ObservationIgnored private var routeGeneration = 0

    /// What a session needs from the app: the routes (with targets), settings and the shared log.
    struct Context {
        /// The host's routes in preference order (LAN first), each with its Keychain target.
        var routes: () -> [(route: HostRoute, target: String)]
        var clientId: String
        var appVersion: String
        var autoReconnect: () -> Bool
        var allowsMutations: () -> Bool
        var record: (_ level: String, _ message: String) -> Void
        /// Agents changed: their latest state, and ids that left the live list.
        var agentsChanged: (_ agents: [AgentSummary], _ removed: [String]) -> Void = { _, _ in }
        var activityDetail: (_ agent: AgentSummary) -> Void = { _ in }
        /// The daemon's identity, first seen on this connection.
        var learnedServerId: (_ serverId: String) -> Void = { _ in }
    }

    init(host: HostConfig, context: Context, cache: DiskCache? = nil) {
        self.host = host
        self.context = context
        self.cache = cache ?? DiskCache(hostID: host.id)
        let local = LocalLists.load(for: host.id)
        self.local = local
        hiddenForList = ListHidden(local)
        seen = SeenAttention.load(for: host.id)
    }

    public var id: UUID { host.id }

    func rename(_ name: String) { host.name = name }

    /// The host's routes or identity changed (a route added or removed in 设置).
    func update(_ host: HostConfig) {
        let removedActive = activeRouteID.map { id in !host.routes.contains { $0.id == id } } ?? false
        let added = host.routes.contains { route in !self.host.routes.contains { $0.id == route.id } }
        let pinChanged = host.pinnedRouteID != self.host.pinnedRouteID
        self.host = host
        routeStatus = routeStatus.filter { id, _ in host.routes.contains { $0.id == id } }
        if removedActive {
            connect(restart: true)
        } else if pinChanged, let pinned = host.pinnedRouteID {
            if pinned != activeRouteID || connection != .connected { connect(restart: true) }
        } else if pinChanged || added {
            upgradeRoute()
        }
    }

    /// Online through short drops (see `ConnectionPresence`): screens load and keep content off this.
    public var isOnline: Bool { presence.isOnline }
    /// Away past the grace: screens may say so.
    public var isOffline: Bool { presence.isOffline }

    private func updatePresence() {
        var next = presence
        let deadline = next.update(connected: connection == .connected, now: .now)
        if next != presence { presence = next }
        presenceTask?.cancel()
        presenceTask = nil
        guard let deadline else { return }
        presenceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            var settled = self.presence
            settled.settle(now: .now)
            if settled != self.presence { self.presence = settled }
        }
    }

    public var activeRoute: HostRoute? { host.routes.first { $0.id == activeRouteID } }

    /// Shows the cached list right away, then connects.
    func start() {
        setAgents(cache.loadAgents())
        unconfirmedCachedIDs = Set(agents.keys)
        let cachedPins = cache.loadPins()
        if pinnedAt != cachedPins { pinnedAt = cachedPins }
        connect()
    }

    // MARK: - Connection

    /// Let an adopted client recover in place, preserving its SDK subscriptions and queued calls.
    func resumeConnection() {
        suspended = false
        guard !stopped, context.autoReconnect(), !connectInFlight else { return }
        guard activeRouteID != nil, let bridge = startedBridge else {
            reconnectIfNeeded()
            return
        }
        let generation = routeGeneration
        Task {
            guard generation == routeGeneration, !stopped else { return }
            do {
                try await bridge.resumeConnection()
                guard generation == routeGeneration, !stopped else { return }
                if connection != .connected { scheduleFailover() }
                else if case .sent(let date) = pushStatus, Date.now.timeIntervalSince(date) > 6 * 3600 {
                    await registerPushTokens(on: bridge)
                } else if case .failed = pushStatus {
                    await registerPushTokens(on: bridge)
                }
            } catch {
                if generation == routeGeneration, !stopped { connect() }
            }
        }
    }

    /// The app is going to the background: routes still racing are dropped before iOS freezes the
    /// runtime (a frozen attempt holds a socket open that never says hello; the daemon closes it with
    /// 4001 after 15 s). The next foreground reconnects.
    func suspendAttempts() {
        suspended = true
        cancelRetry()
        cancelFailover()
        guard connectInFlight || upgradeTask != nil else { return }
        let connecting = connection != .connected
        connectTask?.cancel()
        upgradeTask?.cancel()
        upgradeTask = nil
        routeGeneration += 1
        connectInFlight = false
        replacingClient = false
        if connecting { connection = .disconnected(nil) }
        let generation = routeGeneration
        Task {
            guard let bridge = try? await bridgeReady?.value, generation == routeGeneration else { return }
            await bridge.dropAttempts()
        }
    }

    public func reconnectIfNeeded() {
        switch connection {
        case .connected, .connecting: break
        case .idle, .disconnected: connect()
        }
    }

    func persist() {
        guard agentsAreLive || !agents.isEmpty else { return }
        cache.saveAgents(Array(agents.values))
        cache.savePins(pinnedAt)
        for model in timelines.values where model.isLive {
            cache.saveTimeline(model.buffer, agentId: model.agentId)
        }
    }

    private var hasVisibleAgents: Bool {
        !agents.isEmpty || archived?.isEmpty == false || !pinnedStandIns.isEmpty
    }

    public func refresh() async {
        guard connection == .connected, let bridge = try? await bridgeReady?.value else {
            reconnectIfNeeded()
            return
        }
        let epoch = directoryEpoch
        await loadDirectory(on: bridge)
        guard epoch == directoryEpoch, connection == .connected else { return }
        if archived != nil { await loadArchived() }
        if !pinnedAt.isEmpty { await loadPinnedAgents(bridge) }
        if server?.supportsFolders == true {
            for agentId in openAgents { try? await bridge.getAgentDetail(agentId) }
        }
    }

    // Releasing a pending SDK subscription rejects its ready promise. Pull-to-refresh and
    // initial attach must share a read, and a failed page cannot declare the socket dead.
    private func loadDirectory(on bridge: PaseoBridge) async {
        if let directoryTask { return await directoryTask.value }
        let epoch = directoryEpoch
        let task = Task {
            defer { if directoryEpoch == epoch { directoryTask = nil } }
            for attempt in 0..<3 {
                guard !Task.isCancelled, epoch == directoryEpoch, connection == .connected else { return }
                do {
                    try await bridge.listAgents(hasVisibleAgents: hasVisibleAgents)
                    return
                } catch {
                    guard !Task.isCancelled, epoch == directoryEpoch, connection == .connected else { return }
                    record("warn", "会话列表加载失败：\(error.localizedDescription)")
                    guard attempt < 2, context.autoReconnect(), !suspended else { return }
                    try? await Task.sleep(for: .seconds(1 << attempt))
                }
            }
        }
        directoryTask = task
        await task.value
    }

    private func invalidateDirectoryRead() {
        directoryEpoch &+= 1
        directoryTask?.cancel()
        directoryTask = nil
    }

    public func measureLatency() async {
        guard let bridge = try? await connectedBridge() else { return }
        latencyMs = try? await bridge.ping()
    }

    /// Connects unless a connect is already under way. Only route changes (`restart`) replace one that is
    /// in flight, and then its attempts are dropped before the new ones open.
    private func connect(restart: Bool = false) {
        guard !stopped else { return }
        if connectInFlight && !restart { return }
        // A pinned route is the only one tried (设置 › 主机 › 线路); 自动 races them all.
        let routes = RoutePlan.candidates(context.routes(), pinned: host.pinnedRouteID)
        guard !routes.isEmpty else {
            connection = .disconnected("找不到该主机的连接凭据，请重新添加")
            return
        }
        // Sockets of a replaced connect or of a route upgrade still racing.
        let dropping = connectInFlight || upgradeTask != nil
        connectTask?.cancel()
        upgradeTask?.cancel()
        cancelRetry()
        cancelFailover()
        invalidateDirectoryRead()
        routeGeneration += 1
        let generation = routeGeneration
        connectInFlight = true
        replacingClient = true
        connectStarts += 1
        connection = .connecting
        record("info", routes.count > 1 ? "连接（\(routes.map(\.route.title).joined(separator: " / "))）" : "连接")
        let replacing = activeRouteID != nil
        connectTask = Task {
            defer {
                if generation == routeGeneration {
                    connectInFlight = false
                    replacingClient = false
                }
            }
            do {
                let bridge = try await ensureBridge()
                guard !Task.isCancelled, generation == routeGeneration, !stopped else { return }
                // A replaced connect's sockets close before this one's open.
                if dropping { await bridge.dropAttempts() }
                // One connection per host: the client being replaced (a dead route, a route given up on)
                // would otherwise keep reconnecting with this app's client id while the new routes race.
                if replacing { try? await bridge.disconnect() }
                // stop() owns shutdown. A cancelled generation can share the runtime with its successor.
                guard !Task.isCancelled, generation == routeGeneration, !stopped else { return }
                guard let (route, info) = try await race(routes, on: bridge, purpose: "connect", generation: generation) else { return }
                guard !Task.isCancelled else { return }
                // The route is already adopted. Slow directory/pin loads must not mask socket events.
                connectInFlight = false
                replacingClient = false
                await attach(route, info: info, bridge: bridge)
            } catch {
                guard !Task.isCancelled, generation == routeGeneration, !stopped else { return }
                activeRouteID = nil
                agentsAreLive = false
                connection = .disconnected(error.localizedDescription)
                record("error", "连接失败：\(error.localizedDescription)")
                if case BridgeError.connectionTimeout = error { scheduleRetry() }
            }
        }
    }

    /// Connects `routes` side by side and adopts the winner (`RouteRace`: first to connect, LAN
    /// preferred within 300 ms). A route reaching a different daemon than this host's is refused.
    /// Returns nil when a newer connect took over.
    private func race(_ routes: [(route: HostRoute, target: String)], on bridge: PaseoBridge, purpose: String,
                      generation: Int) async throws -> (HostRoute, ServerInfo)? {
        let expected = host.serverId
        let reconnect = context.autoReconnect()
        let clientId = context.clientId
        // Include the build in daemon logs without adding a personal/device identifier.
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        let appVersion = context.appVersion + (build.map { "+\($0)" } ?? "")
        // A delayed cancellation must never drop a later attempt at the same route.
        let raceID = UUID()
        let slots = routes.map { "\(purpose):\(raceID):\($0.route.id)" }
        var race = RouteRace(count: routes.count)
        var infos: [Int: ServerInfo] = [:]
        var failures: [String] = []
        var timedOut = false
        for entry in routes { routeStatus[entry.route.id] = .connecting }

        enum Event: Sendable {
            case done(Int, ServerInfo?, BridgeError?)
            case window
        }
        let outcome: Result<(HostRoute, ServerInfo), Error>? = await withTaskGroup(of: Event.self) { group in
            for (index, entry) in routes.enumerated() {
                let slot = slots[index]
                let target = entry.target
                group.addTask {
                    await withTaskCancellationHandler {
                        do {
                            try Task.checkCancellation()
                            let info = try await bridge.attempt(slot: slot, target: target, clientId: clientId,
                                                                appVersion: appVersion, reconnect: reconnect, serverId: expected)
                            return .done(index, info, nil)
                        } catch {
                            return .done(index, nil, error as? BridgeError ?? .runtime(error.localizedDescription))
                        }
                    } onCancel: {
                        Task { await bridge.dropAttempt(slot: slot) }
                    }
                }
            }
            var timing = false
            while let event = await group.next() {
                guard !Task.isCancelled, generation == routeGeneration, !stopped else {
                    group.cancelAll()
                    for slot in slots { await bridge.dropAttempt(slot: slot) }
                    return nil
                }
                switch event {
                case .window:
                    race.closeWindow()
                case .done(let index, let info, let error):
                    let route = routes[index].route
                    if let info, expected == nil || info.serverId == nil || info.serverId == expected {
                        infos[index] = info
                        race.record(index, connected: true)
                        routeStatus[route.id] = .reachable(connectMs: info.connectMs)
                    } else {
                        if case .connectionTimeout = error { timedOut = true }
                        let reason = info == nil ? error?.localizedDescription ?? "无法连接" : "连到的不是这台主机的守护进程"
                        race.record(index, connected: false)
                        routeStatus[route.id] = .unreachable(reason)
                        failures.append("\(route.title)：\(reason)")
                    }
                }
                switch race.decision {
                case .pending:
                    continue
                case .wait:
                    if !timing {
                        timing = true
                        group.addTask {
                            try? await Task.sleep(for: RouteRace.preferenceWindow)
                            return .window
                        }
                    }
                case .chosen(let index):
                    group.cancelAll()
                    // A newer connect started meanwhile: leave the adopting to it.
                    guard generation == routeGeneration, !stopped, !Task.isCancelled,
                          purpose != "fallback" || connection != .connected else {
                        for slot in slots { await bridge.dropAttempt(slot: slot) }
                        return nil
                    }
                    // Adopting drops the other attempts, so the group's remaining tasks end promptly.
                    do {
                        _ = try await bridge.adopt(slot: slots[index], fallback: purpose == "fallback")
                        // From here on, events come from the adopted client.
                        if purpose == "connect" { replacingClient = false }
                        return .success((routes[index].route, infos[index]!))
                    } catch {
                        return .failure(error)
                    }
                case .allFailed:
                    group.cancelAll()
                    for slot in slots { await bridge.dropAttempt(slot: slot) }
                    let message = failures.joined(separator: "；")
                    return .failure(timedOut ? BridgeError.connectionTimeout(message) : BridgeError.runtime(message))
                }
            }
            return .failure(BridgeError.runtime("无法连接"))
        }
        return try outcome?.get()
    }

    /// The adopted route is live: list, reopen open conversations (their rows stay on screen and
    /// refresh from the new tail), watch workspaces, measure.
    private func attach(_ route: HostRoute, info: ServerInfo, bridge: PaseoBridge) async {
        guard !stopped else { return }
        cancelRetry()
        retryDelay = 1
        invalidateDirectoryRead()
        let epoch = directoryEpoch
        let switched = activeRouteID != nil && activeRouteID != route.id && connection == .connected
        server = info
        activeRouteID = route.id
        connection = .connected
        record("info", switched ? "已切换到\(route.title)线路" : "已连接（\(route.title)，守护进程 \(info.version ?? "?")）")
        if host.serverId == nil, let serverId = info.serverId { context.learnedServerId(serverId) }
        if coldStart == nil, let started = bridgeStartedAt {
            coldStart = ColdStart(transport: info.transport, connectedMs: started.elapsedMs, firstListMs: nil)
        }
        Task { [weak self] in _ = try? await self?.providers(cwd: nil) }
        // A slow page of workspaces must never delay APNs or Live Activity registration.
        await registerPushTokens(on: bridge)
        guard epoch == directoryEpoch, connection == .connected else { return }
        // Pins, and workspace titles as they change (a rename elsewhere, a generated title). Started
        // alongside the list: over a relay each page takes seconds, and pins arrive page by page.
        let pinsTask = Task { [weak self] in
            do { try await bridge.listPins() } catch { self?.record("warn", "工作区列表加载失败：\(error.localizedDescription)") }
        }
        // A relay can take many seconds to download the full directory. Resubscribe the
        // visible conversation and terminal immediately, in parallel with the directory.
        for agentId in openAgents {
            Task { [weak self] in
                guard let self, self.directoryEpoch == epoch, self.openAgents.contains(agentId) else { return }
                if info.supportsFolders || self.agents[agentId] == nil {
                    Task { try? await bridge.getAgentDetail(agentId) }
                }
                async let children: Void = bridge.watchProviderChildren(agentId)
                async let queue: Void = bridge.watchQueue(agentId)
                _ = try? await bridge.openTimeline(agentId: agentId)
                _ = try? await (children, queue)
            }
        }
        for terminal in terminalConnections.values { Task { await attach(terminal) } }
        await loadDirectory(on: bridge)
        guard epoch == directoryEpoch, connection == .connected else { return }
        await pinsTask.value
        guard epoch == directoryEpoch, connection == .connected else { return }
        Task { await loadPinnedAgents(bridge) }
        latencyMs = try? await bridge.ping()
    }

    // MARK: - Routes

    /// Connected on a less preferred route (relay): try the preferred ones (LAN) and switch when one
    /// connects. The open conversation stays on screen. Runs on network changes and new routes.
    public func upgradeRoute() {
        guard !stopped, connection == .connected, upgradeTask == nil, host.pinnedRouteID == nil,
              let active = activeRouteID else { return }
        let routes = context.routes()
        guard let index = routes.firstIndex(where: { $0.route.id == active }), index > 0 else { return }
        let better = Array(routes[..<index])
        let generation = routeGeneration
        upgradeTask = Task {
            defer { upgradeTask = nil }
            guard let bridge = try? await bridgeReady?.value,
                  let (route, info) = try? await race(better, on: bridge, purpose: "upgrade", generation: generation),
                  !Task.isCancelled else { return }
            await attach(route, info: info, bridge: bridge)
        }
    }

    /// The network changed: on LAN, leaving it fails over at once; on relay, LAN may be back.
    public func networkChanged(hasLocalNetwork: Bool) {
        guard !stopped, !suspended else { return }
        if connection != .connected {
            if context.autoReconnect() { resumeConnection() }
            return
        }
        // A pinned route stays put; the SDK keeps retrying it.
        guard host.pinnedRouteID == nil else { return }
        switch RoutePlan.onPathChange(active: activeRoute?.kind, routeCount: host.routes.count, hasLocalNetwork: hasLocalNetwork) {
        case .none: break
        case .upgrade: upgradeRoute()
        case .failover:
            record("info", "已离开局域网，改用其他线路")
            connect(restart: true)
        }
    }

    /// Tries every route once (设置 › 主机 › 测试线路) without touching the live connection.
    public func probeRoutes() async {
        guard let bridge = try? await bridgeReady?.value else { return }
        let clientId = ProbeIdentity.clientId(for: context.clientId)
        let appVersion = context.appVersion
        let expected = host.serverId
        await withTaskGroup(of: (UUID, RouteStatus).self) { group in
            for entry in context.routes() where entry.route.id != activeRouteID {
                let routeID = entry.route.id
                let target = entry.target
                routeStatus[routeID] = .connecting
                group.addTask {
                    do {
                        let info = try await bridge.probe(target: target, clientId: clientId, appVersion: appVersion, serverId: expected)
                        let foreign = expected != nil && info.serverId != nil && info.serverId != expected
                        return (routeID, foreign ? .unreachable("连到的不是这台主机的守护进程") : .reachable(connectMs: info.connectMs))
                    } catch {
                        return (routeID, .unreachable(error.localizedDescription))
                    }
                }
            }
            for await (routeID, status) in group { routeStatus[routeID] = status }
        }
        await measureLatency()
    }

    /// Disconnects and releases the JavaScript runtime (the host was disabled or removed).
    func stop(persisting: Bool = true) {
        stopped = true
        connectInFlight = false
        replacingClient = false
        connectTask?.cancel()
        upgradeTask?.cancel()
        cancelRetry()
        cancelFailover()
        invalidateDirectoryRead()
        saveTask?.cancel()
        if persisting { persist() }
        connection = .idle
        agentsAreLive = false
        server = nil
        for terminal in terminalConnections.values { terminal.connectionLost() }
        terminalConnections.removeAll()
        let bridge = bridgeReady
        bridgeReady = nil
        startedBridge = nil
        Task {
            guard let bridge = try? await bridge?.value else { return }
            try? await bridge.disconnect()
            await bridge.shutdown()
        }
    }

    private func ensureBridge() async throws -> PaseoBridge {
        if bridgeReady == nil {
            let started = ContinuousClock.now
            bridgeStartedAt = started
            let bridge = PaseoBridge(
                onEvent: { [weak self] event in
                    // FIFO onto the main actor: snapshots and later batches keep their order.
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event) } }
                },
                onLog: { [weak self] level, message in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.record(level, message) } }
                },
                onTerminal: { [weak self] id, chunks in self?.terminalConnections[id]?.receive(chunks) })
            bridgeReady = Task {
                try await bridge.start()
                return bridge
            }
        }
        do {
            let bridge = try await bridgeReady!.value
            startedBridge = bridge
            return bridge
        } catch {
            bridgeReady = nil
            throw error
        }
    }

    private func record(_ level: String, _ message: String) {
        context.record(level, "\(host.name)：\(message)")
    }

    // MARK: - Events

    func handle(_ event: BridgeEvent) {
        guard !stopped else { return }
        switch event {
        case .connection(let status, let error, let retrying):
            if replacingClient { return }
            switch status {
            case "connecting" where connection != .connected: connection = .connecting
            case "connected":
                let wasDown = connection != .connected
                connection = .connected
                cancelFailover()
                cancelRetry()
                retryDelay = 1
                // The SDK resubscribes on its own socket reconnect; attaching again makes sure the
                // screen is restored even when that resubscribe was refused.
                if wasDown {
                    if let bridge = startedBridge { Task { await registerPushTokens(on: bridge) } }
                    for terminal in terminalConnections.values { Task { await attach(terminal) } }
                    for agentId in openAgents where server?.supportsFolders == true || agents[agentId] == nil {
                        Task { try? await connectedBridge().getAgentDetail(agentId) }
                    }
                }
            case "disconnected":
                connection = .disconnected(error)
                isRetrying = retrying && context.autoReconnect()
                invalidateDirectoryRead()
                if devicePushToken != nil { pushStatus = .waiting }
                agentsAreLive = false
                for terminal in terminalConnections.values { terminal.connectionLost() }
                record("warn", "连接断开\(error.map { "：\($0)" } ?? "")")
                scheduleFailover()
            default: break
            }
        case .serverInfo(let info):
            guard !replacingClient, activeRouteID != nil else { return }
            let gainedQueue = server?.hasServerQueue != true && info.hasServerQueue == true
            let gainedChildren = server?.canProviderChildren != true && info.canProviderChildren == true
            let regainedDirectory = server?.canStandalone != true && info.canStandalone == true
            server = info
            if gainedQueue || gainedChildren || regainedDirectory {
                Task {
                    guard let bridge = try? await connectedBridge() else { return }
                    if regainedDirectory {
                        await loadDirectory(on: bridge)
                        _ = try? await bridge.listPins()
                    }
                    for agentId in openAgents {
                        if gainedQueue { try? await bridge.watchQueue(agentId) }
                        if gainedChildren { try? await bridge.watchProviderChildren(agentId) }
                    }
                }
            }
        case .agentDetail(let incoming):
            let agent = stamped(incoming)
            context.activityDetail(agent)
            if openAgents.contains(agent.id), agentDetails[agent.id] != agent { agentDetails[agent.id] = agent }
            if let live = agents[agent.id], let updated = withFolder(from: agent, in: live) {
                agents[agent.id] = updated
                scheduleAgentsSave()
            }
            if let index = archived?.firstIndex(where: { $0.id == agent.id }),
               let updated = withFolder(from: agent, in: archived![index]) {
                archived?[index] = updated
            }
            if let pinned = pinnedArchived[agent.id], let updated = withFolder(from: agent, in: pinned) {
                pinnedArchived[agent.id] = updated
            }
        case .archivePreview(let firstPages):
            if archived == nil && connection == .connected { receiveArchived(firstPages) }
        case .agents(let reset, let upserts, let removals):
            receiveAgents(reset: reset, upserts: upserts, removals: removals)
        case .pins(let reset, let pins):
            if reset {
                let next = pins.compactMapValues { $0 }
                if pinnedAt != next {
                    pinnedAt = next
                    scheduleAgentsSave()
                }
            } else {
                var changed = false
                for (id, at) in pins where pinnedAt[id] != at {
                    pinnedAt[id] = at
                    changed = true
                }
                if changed { scheduleAgentsSave() }
            }
        case .timeline(let agentId, let epoch, let reset, let rows, let hasOlder):
            guard let model = timelines[agentId] else { return }
            if reset {
                model.buffer.reset(epoch: epoch, rows: rows, hasOlder: hasOlder ?? false)
                model.isLive = true
                model.error = nil
                if let started = openStartedAt.removeValue(forKey: agentId) {
                    record("info", "打开会话：最近 \(rows.count) 行，\(started.elapsedMs) ms")
                }
            } else {
                model.buffer.upsert(rows, epoch: epoch)
            }
        case .providerChildren(let parentId, let list):
            if openAgents.contains(parentId) { providerChildren[parentId] = list }
        case .providerChildChanged(let parentId, let childId):
            guard openAgents.contains(parentId) else { return }
            if let childId {
                let ref = ProviderChildRef(parent: AgentRef(hostID: id, agentId: parentId), childId: childId)
                providerChildRevisions[ref, default: 0] += 1
            } else {
                providerParentRevisions[parentId, default: 0] += 1
            }
        case .serverQueue(let agentId, let queue):
            if openAgents.contains(agentId) { serverQueues[agentId] = queue }
        case .timelineError(let agentId, let error):
            timelines[agentId]?.error = error
        case .workspaceName(let workspaceId, let name):
            // Agent updates carry the title only when the agent itself changes.
            var changed = false
            for id in agents.keys where agents[id]?.workspaceId == workspaceId && agents[id]?.workspaceName != name {
                agents[id]?.workspaceName = name
                changed = true
            }
            if changed { scheduleAgentsSave() }
            if let archived {
                let updated = archived.map { agent in
                    var agent = agent
                    if agent.workspaceId == workspaceId { agent.workspaceName = name }
                    return agent
                }
                if updated != archived { self.archived = updated }
            }
        }
    }

    private func withFolder(from incoming: AgentSummary, in agent: AgentSummary) -> AgentSummary? {
        guard agent.folder != incoming.folder || agent.folderProject != incoming.folderProject else { return nil }
        var updated = agent
        updated.folder = incoming.folder
        updated.folderProject = incoming.folderProject
        return updated
    }

    private func receiveAgents(reset: Bool, upserts: [AgentSummary], removals: [String]) {
        var pruned = false
        for agent in upserts where seen.prune(agent) { pruned = true }
        if reset, seen.keep(Set(upserts.map(\.id))) { pruned = true }
        if pruned { seen.save(for: host.id) }
        let normalized = upserts.map(stamped)

        if !agentsAreLive { agentsAreLive = true }
        if let started = bridgeStartedAt, coldStart?.firstListMs == nil {
            coldStart?.firstListMs = started.elapsedMs
        }

        var changed: [AgentSummary] = []
        var removed: [String] = []
        if reset {
            let next = liveDictionary(normalized)
            changed = normalized.filter { !$0.isArchived && agents[$0.id] != $0 }
            removed = agents.keys.filter { next[$0] == nil }
            if !changed.isEmpty || !removed.isEmpty { agents = next }
            if let archived, archived.contains(where: { next[$0.id] != nil }) {
                self.archived = archived.filter { next[$0.id] == nil }
            }
            for id in pinnedArchived.keys.filter({ next[$0] != nil }) { pinnedArchived[id] = nil }
            // An archive notification may have arrived while the reset was being assembled.
            for agent in normalized where agent.isArchived && apply(agent) { changed.append(agent) }
        } else {
            for agent in normalized where apply(agent) { changed.append(agent) }
            for id in removals where agents[id] != nil {
                agents[id] = nil
                removed.append(id)
            }
        }
        for agent in normalized where openAgents.contains(agent.id) && agentDetails[agent.id] != agent {
            agentDetails[agent.id] = agent
        }
        for id in removals where agentDetails[id] != nil { agentDetails[id] = nil }
        if !changed.isEmpty || !removed.isEmpty { scheduleAgentsSave() }
        if !unconfirmedCachedIDs.isEmpty {
            let changedIDs = Set(changed.map(\.id))
            for agent in normalized where unconfirmedCachedIDs.remove(agent.id) != nil && !changedIDs.contains(agent.id) {
                changed.append(agent)
            }
            if reset { unconfirmedCachedIDs.removeAll() }
            else { unconfirmedCachedIDs.subtract(removals) }
        }
        if !changed.isEmpty || !removed.isEmpty { context.agentsChanged(changed, removed) }
    }

    private func cancelRetry() {
        retryTask?.cancel()
        retryTask = nil
        isRetrying = false
    }

    // The SDK stops retrying once an unadopted attempt hits its deadline. Only a
    // transient timeout gets another race. Bad credentials and foreign hosts do not.
    private func scheduleRetry() {
        guard !stopped, !suspended, context.autoReconnect(), retryTask == nil else { return }
        isRetrying = true
        let delay = retryDelay
        retryDelay = min(30, delay * 2)
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, !self.stopped, !self.suspended else { return }
            self.retryTask = nil
            self.isRetrying = false
            guard self.context.autoReconnect(), self.activeRouteID == nil else { return }
            self.reconnectIfNeeded()
        }
    }

    private func cancelFailover() {
        failoverTask?.cancel()
        failoverTask = nil
    }

    /// The SDK is already redialing the adopted route. Give other routes a chance
    /// without tearing that socket down halfway through a slow relay handshake.
    private func scheduleFailover() {
        guard host.routes.count > 1, host.pinnedRouteID == nil, !stopped, !suspended,
              context.autoReconnect(), failoverTask == nil, let active = activeRouteID,
              let bridge = startedBridge else { return }
        let generation = routeGeneration
        failoverTask = Task {
            defer { if !Task.isCancelled { failoverTask = nil } }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !stopped, !suspended, generation == routeGeneration, connection != .connected,
                      context.autoReconnect(), host.pinnedRouteID == nil else { return }
                let alternatives = context.routes().filter { $0.route.id != active }
                guard !alternatives.isEmpty else { return }
                do {
                    guard let (route, info) = try await race(alternatives, on: bridge, purpose: "fallback",
                                                            generation: generation),
                          generation == routeGeneration, !stopped else { return }
                    await attach(route, info: info, bridge: bridge)
                    return
                } catch BridgeError.connectionTimeout {
                    continue
                } catch { return }
            }
        }
    }

    private func stamped(_ agent: AgentSummary) -> AgentSummary {
        var agent = seen.apply(agent)
        agent.hostID = host.id
        return agent
    }

    /// Archived agents leave the live list and join the archived one (if loaded), and back.
    @discardableResult
    private func apply(_ agent: AgentSummary) -> Bool {
        let current = agents[agent.id]
        let archivedIndex = archived?.firstIndex { $0.id == agent.id }
        let pinned = pinnedArchived[agent.id]
        if agent.isArchived {
            if current != nil { agents[agent.id] = nil }
            if let pinned, pinned != agent { pinnedArchived[agent.id] = agent }
            if let archived, archivedIndex.map({ archived[$0] != agent }) ?? true {
                if let archivedIndex { self.archived?.remove(at: archivedIndex) }
                self.archived?.insert(agent, at: 0)
                return true
            }
            return current != nil || (pinned != nil && pinned != agent)
        }
        if current != agent { agents[agent.id] = agent }
        if pinned != nil { pinnedArchived[agent.id] = nil }
        if let archivedIndex { archived?.remove(at: archivedIndex) }
        return current != agent || pinned != nil || archivedIndex != nil
    }

    /// The list arrives in pages and then as live batches; write the cache once it settles.
    private func scheduleAgentsSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            cache.saveAgents(Array(agents.values))
            cache.savePins(pinnedAt)
        }
    }

    private func setAgents(_ list: [AgentSummary]) {
        let next = liveDictionary(list.map(stamped))
        if agents != next { agents = next }
    }

    private func liveDictionary(_ list: [AgentSummary]) -> [String: AgentSummary] {
        Dictionary(list.lazy.filter { !$0.isArchived }.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    }

    /// Mark-unread works per workspace on the daemon (it picks the workspace's latest
    /// finished conversation), so it is only offered when this is the only one there.
    public func canMarkUnread(_ agent: AgentSummary) -> Bool {
        guard server?.canMarkUnread == true, let workspaceId = agent.workspaceId,
              agent.bucket == .done, !agent.isArchived else { return false }
        return !agents.values.contains { $0.workspaceId == workspaceId && $0.id != agent.id }
    }

    public func isPinned(_ agent: AgentSummary) -> Bool {
        agent.workspaceId.map { pinnedAt[$0] != nil } ?? false
    }

    /// Pinned workspaces with no live conversation listed (past the listed pages, or only archived
    /// ones) still get a row, as in the official sidebar: their newest conversation, fetched once
    /// both lists are in. A live one joins the list; an archived one stands in.
    private func loadPinnedAgents(_ bridge: PaseoBridge) async {
        let listed = Set(agents.values.compactMap(\.workspaceId))
        let missing = pinnedAt.keys.filter { !listed.contains($0) }
        guard !missing.isEmpty else { return }
        do {
            receivePinnedAgents(try await bridge.pinnedAgents(workspaceIds: missing))
        } catch {
            record("warn", "置顶工作区的对话加载失败：\(error.localizedDescription)")
        }
    }

    func receivePinnedAgents(_ incoming: [AgentSummary]) {
        let normalized = incoming.map(stamped)
        let changed = normalized.filter { !$0.isArchived && apply($0) }
        let next = Dictionary(normalized.lazy.filter(\.isArchived).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        if pinnedArchived != next { pinnedArchived = next }
        if !changed.isEmpty {
            scheduleAgentsSave()
            context.agentsChanged(changed, [])
        }
    }

    /// Stand-ins still needed: pinned, and their workspace has no live conversation listed.
    public var pinnedStandIns: [AgentSummary] {
        guard !pinnedArchived.isEmpty else { return [] }
        let listed = Set(agents.values.compactMap(\.workspaceId))
        return pinnedArchived.values.filter { isPinned($0) && !listed.contains($0.workspaceId ?? "") }
    }

    public func loadArchived() async {
        guard let bridge = try? await connectedBridge() else { return }
        do {
            let epoch = directoryEpoch
            let result = try await bridge.listArchived(preview: archived == nil)
            guard epoch == directoryEpoch, connection == .connected, !stopped else { return }
            receiveArchived(result)
        } catch {
            record("error", "已归档列表加载失败：\(error.localizedDescription)")
        }
    }

    func receiveArchived(_ incoming: [AgentSummary]) {
        let next = incoming.map(stamped)
        if archived != next { archived = next }
    }

    // MARK: - Device-only lists

    func updateLocal(_ change: (inout LocalLists) -> Void) {
        var next = local
        change(&next)
        guard next != local else { return }
        if next.hiddenAgents != local.hiddenAgents || next.hiddenProjects != local.hiddenProjects {
            let hidden = ListHidden(next)
            if hiddenForList != hidden { hiddenForList = hidden }
        }
        local = next
        local.save(for: host.id)
    }

    // MARK: - Conversations

    public func timeline(for agentId: String) -> TimelineModel {
        if let model = timelines[agentId] { return model }
        let model = TimelineModel(agentId: agentId, cached: cache.loadTimeline(agentId: agentId))
        timelines[agentId] = model
        return model
    }

    public func open(_ agentId: String) async {
        let model = timeline(for: agentId)
        openAgents.insert(agentId)
        // While disconnected, connect() opens it once the socket is back.
        guard connection == .connected, let bridge = try? await bridgeReady?.value else { return }
        openStartedAt[agentId] = .now
        if server?.supportsFolders == true || agents[agentId] == nil {
            Task { try? await bridge.getAgentDetail(agentId) }
        }
        // The queue and child subscriptions must not serialize the visible timeline request.
        async let children: Void = bridge.watchProviderChildren(agentId)
        async let queue: Void = bridge.watchQueue(agentId)
        guard openAgents.contains(agentId) else { return }
        do {
            try await bridge.openTimeline(agentId: agentId)
        } catch {
            model.error = error.localizedDescription
        }
        _ = try? await (children, queue)
        guard openAgents.contains(agentId) else { return }
        // Opening a finished conversation reads it, as in the official app; a pending
        // permission keeps its attention until answered.
        if let agent = agents[agentId], agent.isUnread, agent.attentionReason != "permission", context.allowsMutations() {
            await clearAttention(agent)
        }
    }

    public func close(_ agentId: String) {
        openAgents.remove(agentId)
        if agentDetails[agentId] != nil { agentDetails[agentId] = nil }
        serverQueues[agentId] = nil
        providerChildren[agentId] = nil
        providerParentRevisions[agentId] = nil
        providerChildRevisions = providerChildRevisions.filter { $0.key.parent.agentId != agentId }
        if let model = timelines.removeValue(forKey: agentId), model.isLive {
            cache.saveTimeline(model.buffer, agentId: agentId)
        }
        Task {
            guard !openAgents.contains(agentId) else { return }
            try? await bridgeReady?.value.unwatchProviderChildren(agentId)
            try? await bridgeReady?.value.unwatchQueue(agentId)
            try? await bridgeReady?.value.closeTimeline(agentId: agentId)
        }
    }

    public func providerChildRevision(_ ref: ProviderChildRef) -> Int {
        guard ref.parent.hostID == id else { return 0 }
        return (providerChildRevisions[ref] ?? 0) + (providerParentRevisions[ref.parent.agentId] ?? 0)
    }

    public func refreshProviderChildren(_ parentId: String) async throws {
        try await connectedBridge().watchProviderChildren(parentId)
    }

    public func providerChildTimeline(_ ref: ProviderChildRef, before: String? = nil, after: String? = nil) async throws -> ProviderChildPage {
        guard ref.parent.hostID == id else { throw BridgeError.runtime("子任务属于另一台主机") }
        return try await connectedBridge().providerChildTimeline(parentId: ref.parent.agentId, childId: ref.childId,
                                                                direction: before != nil ? "before" : after != nil ? "after" : "tail",
                                                                cursor: before ?? after)
    }

    public func loadOlder(_ agentId: String) async {
        guard let model = timelines[agentId], model.isLive, model.buffer.hasOlder, !model.isLoadingOlder,
              let bridge = try? await bridgeReady?.value else { return }
        model.isLoadingOlder = true
        defer { model.isLoadingOlder = false }
        do {
            let page = try await bridge.loadOlder(agentId: agentId)
            if page.epoch == model.buffer.epoch {
                model.buffer.prepend(page.rows, hasOlder: page.hasOlder)
            }
        } catch {
            model.error = error.localizedDescription
        }
    }

    // MARK: - Files (read-only)

    /// An image file on this host, through the daemon's file read, capped at `ImageSource.maxBytes`.
    public func readImage(cwd: String, path: String) async throws -> Data {
        try await connectedBridge().readImage(cwd: cwd, path: path, maxBytes: ImageSource.maxBytes)
    }

    public func fileSize(cwd: String, path: String) async -> Int? {
        guard let bridge = try? await connectedBridge() else { return nil }
        return (try? await bridge.fileSize(cwd: cwd, path: path)) ?? nil
    }

    // MARK: - New conversation

    public func launchOptions() async throws -> LaunchOptions {
        try await connectedBridge().launchOptions()
    }

    public func providers(cwd: String?) async throws -> [ProviderInfo] {
        let entries = try await connectedBridge().providers(cwd: cwd)
        rememberProviderBases(entries)
        return entries
    }

    func rememberProviderBases(_ entries: [ProviderInfo]) {
        for entry in entries where providerBases[entry.id] != entry.baseProvider {
            providerBases[entry.id] = entry.baseProvider
        }
    }

    public func workspaceChoices(projectId: String) async throws -> [WorkspaceOption] {
        try await connectedBridge().workspaceChoices(projectId: projectId)
    }

    public func worktreeOptions(cwd: String) async throws -> WorktreeOptions {
        try await connectedBridge().worktreeOptions(cwd: cwd)
    }

    public func checkoutStatus(cwd: String) async throws -> CheckoutStatus {
        try await connectedBridge().checkoutStatus(cwd: cwd)
    }

    public func checkoutDiff(cwd: String, mode: DiffMode) async throws -> CheckoutDiff {
        try await connectedBridge().checkoutDiff(cwd: cwd, mode: mode)
    }

    /// Returns the new agent's id.
    func createConversation(_ launch: LaunchRequest) async throws -> String {
        try await mutatingBridge().createConversation(launch)
    }

    // MARK: - Actions

    func send(_ text: String, to agentId: String, behavior: SendBehavior, messageId: String,
              images: [OutgoingImage], attachments: [String], legacyAutoSend: Bool) async throws -> MessageAdmission {
        try await mutatingBridge().sendMessage(agentId: agentId, text: text, behavior: behavior, messageId: messageId,
                                               images: images, attachments: attachments, legacyAutoSend: legacyAutoSend)
    }

    func withdrawQueue(agentId: String, messageId: String, edit: Bool) async throws -> QueuedDraft {
        try await mutatingBridge().withdrawQueue(agentId: agentId, messageId: messageId, edit: edit)
    }

    func promoteQueue(agentId: String, messageId: String, behavior: SendBehavior) async throws -> MessageAdmission {
        let bridge = try await mutatingBridge()
        guard serverQueues[agentId]?.promotableItem?.id == messageId else {
            throw BridgeError.runtime("队列已更新，请从第一条开始发送。")
        }
        return try await bridge.promoteQueue(agentId: agentId, messageId: messageId, behavior: behavior)
    }

    /// Rewinds to a prompt. A conversation rewind changes the timeline, so an open one is read again.
    func rewind(_ agentId: String, to messageId: String, mode: RewindMode) async throws {
        try await mutatingBridge().rewindAgent(agentId: agentId, messageId: messageId, mode: mode)
        if mode != .files, openAgents.contains(agentId) { await open(agentId) }
    }

    func cancel(_ agentId: String) async throws {
        try await mutatingBridge().cancelAgent(agentId: agentId)
    }

    func respond(to request: PermissionRequest, of agentId: String, _ response: PermissionResponse) async throws {
        try await mutatingBridge().respondToPermission(agentId: agentId, requestId: request.id, response: response)
    }

    /// A notification's answer: by id, whether or not the request has been listed on this connection yet.
    func respond(requestId: String, of agentId: String, _ response: PermissionResponse, timeoutMs: Int) async throws {
        try await mutatingBridge().respondToPermission(agentId: agentId, requestId: requestId, response: response, timeoutMs: timeoutMs)
    }

    /// Connected, and the socket answers a ping within `timeout` (after a suspension `connection` may
    /// still say connected while the socket is long dead).
    func isResponsive(within timeout: Duration) async -> Bool {
        guard let bridge = try? await connectedBridge() else { return false }
        // Not a task group: it would wait for a ping that a dead socket never answers.
        let once = Once()
        return await withCheckedContinuation { (result: CheckedContinuation<Bool, Never>) in
            Task { @MainActor in
                let answered = (try? await bridge.ping()) != nil
                if once.claim() { result.resume(returning: answered) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                if once.claim() { result.resume(returning: false) }
            }
        }
    }

    /// Drops whatever this session holds (a dead socket, a stuck attempt) and connects afresh.
    public func reconnectNow() {
        connect(restart: true)
    }

    /// Leaves the list right away. On failure the row comes back (unless something newer
    /// replaced it) and the list resyncs, since the daemon may have archived it anyway.
    func archive(_ agent: AgentSummary) async throws {
        let bridge = try await mutatingBridge()
        agents[agent.id] = nil
        do {
            try await bridge.archiveAgent(agent.id)
            if archived != nil, !archived!.contains(where: { $0.id == agent.id }) {
                var gone = agent
                gone.archivedAt = Date.now.timeIntervalSince1970 * 1000
                archived!.insert(gone, at: 0)
            }
        } catch {
            if agents[agent.id] == nil { agents[agent.id] = agent }
            Task { await refresh() }
            throw error
        }
    }

    func unarchive(_ agent: AgentSummary) async throws {
        try await mutatingBridge().unarchiveAgent(agent.id)
    }

    func delete(_ agent: AgentSummary) async throws {
        let bridge = try await mutatingBridge()
        agents[agent.id] = nil
        archived?.removeAll { $0.id == agent.id }
        do {
            try await bridge.deleteAgent(agent.id)
        } catch {
            if agent.isArchived {
                if archived?.contains(where: { $0.id == agent.id }) == false { archived?.insert(agent, at: 0) }
            } else if agents[agent.id] == nil {
                agents[agent.id] = agent
            }
            Task { await refresh() }
            throw error
        }
    }

    /// Renames what the list shows: the workspace title (shared by the workspace's
    /// conversations), or the agent's own title when it has no workspace.
    var canWriteFolders: Bool {
        AgentFolderAccess.canWrite(supported: server?.supportsFolders == true,
                                   writable: context.allowsMutations() && server?.folderWriteAllowed != false,
                                   connected: connection == .connected && !stopped && !replacingClient && activeRouteID != nil)
    }

    private func folderBridge() async throws -> PaseoBridge {
        let bridge = try await mutatingBridge("folders")
        guard canWriteFolders else { throw BridgeError.runtime("主机当前无法修改文件夹") }
        return bridge
    }

    private func readFolderProject(_ project: AgentFolderProject, on bridge: PaseoBridge) async throws -> AgentFolderInventory {
        let result = try await bridge.folderAgents(in: project, writable: context.allowsMutations())
        return AgentFolderInventory(generation: result.generation, agents: result.agents.map(stamped))
    }

    func folderChoices(for agent: AgentSummary) async throws -> [AgentFolderGroup] {
        guard agent.hostID == id, let project = agent.folderProject else { throw BridgeError.runtime("会话所属项目不可用") }
        let bridge = try await folderBridge()
        let inventory = try await readFolderProject(project, on: bridge)
        guard inventory.agents.contains(where: { $0.id == agent.id }) else { throw BridgeError.runtime("会话已离开此项目") }
        return AgentFolderGroup.resolve(inventory.agents).values.sorted {
            let order = $0.folder.name.localizedStandardCompare($1.folder.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    func move(_ agent: AgentSummary, to destination: AgentFolderDestination) async throws {
        guard agent.hostID == id, let project = agent.folderProject else { throw BridgeError.runtime("会话所属项目不可用") }
        guard !folderWriteInProgress else { throw BridgeError.runtime("正在更新这台主机的文件夹") }
        folderWriteInProgress = true
        defer { folderWriteInProgress = false }

        let bridge = try await folderBridge()
        let inventory = try await readFolderProject(project, on: bridge)
        guard let current = inventory.agents.first(where: { $0.id == agent.id && $0.folderProject == project }) else {
            throw BridgeError.runtime("会话已离开此项目")
        }
        guard current.folderKey == agent.folderKey else { throw BridgeError.runtime("会话的文件夹已更改") }
        let value: AgentFolder?
        switch destination {
        case .existing(let key):
            guard key.hostID == id, key.project == project,
                  let folder = AgentFolderGroup.resolve(inventory.agents)[key]?.folder else {
                throw BridgeError.runtime("文件夹已离开此项目")
            }
            if current.folderKey == key { return }
            // Copy the winning presentation and its timestamp when joining an existing folder.
            value = folder
        case .new(let name):
            guard let folder = AgentFolder(id: UUID().uuidString, name: name, updatedAt: folderTime()) else {
                throw BridgeError.runtime("文件夹名称无效")
            }
            value = folder
        case .loose:
            if current.folder == nil { return }
            value = nil
        }
        guard canWriteFolders else { throw BridgeError.runtime("主机当前无法修改文件夹") }
        try await bridge.setAgentFolder(value, agentId: current.id, scope: project, expectedFolderID: current.folder?.id,
                                        generation: inventory.generation, writable: context.allowsMutations()).check()
    }

    func editFolder(_ key: AgentFolderKey, _ edit: AgentFolderEdit) async throws {
        guard key.hostID == id else { throw BridgeError.runtime("文件夹所属主机不可用") }
        guard !folderWriteInProgress else { throw BridgeError.runtime("正在更新这台主机的文件夹") }
        folderWriteInProgress = true
        defer { folderWriteInProgress = false }

        let bridge = try await folderBridge()
        let inventory = try await readFolderProject(key.project, on: bridge)
        guard let current = AgentFolderGroup.resolve(inventory.agents)[key]?.folder else {
            throw BridgeError.runtime("文件夹已不存在")
        }
        let value: AgentFolder?
        switch edit {
        case .disband:
            value = nil
        case .rename(let name):
            guard let folder = AgentFolder(id: current.id, name: name, colorIndex: current.colorIndex,
                                           customColor: current.customColor, updatedAt: folderTime()) else {
                throw BridgeError.runtime("文件夹名称无效")
            }
            value = folder
        case .color(let index):
            guard let folder = AgentFolder(id: current.id, name: current.name, colorIndex: index, updatedAt: folderTime()) else {
                throw BridgeError.runtime("文件夹颜色无效")
            }
            value = folder
        }
        guard canWriteFolders else { throw BridgeError.runtime("主机当前无法修改文件夹") }
        let targets = AgentFolderGroup.targets(for: key, in: inventory.agents)
        try await bridge.setAgentFolders(value, agentIds: targets, scope: key.project, expectedFolderID: key.folderID,
                                         generation: inventory.generation, writable: context.allowsMutations()).check()
    }

    private func folderTime() -> Double { (Date().timeIntervalSince1970 * 1000).rounded(.down) }

    func rename(_ agent: AgentSummary, to name: String) async throws {
        let bridge = try await mutatingBridge()
        // A sub-agent shares its parent's workspace and shows its own title, so that is what changes.
        guard let workspaceId = agent.workspaceId, !agent.isSubAgent else {
            try await bridge.renameAgent(agent.id, to: name)
            return
        }
        let previous = agents.values.filter { $0.workspaceId == workspaceId }
        for var member in previous {
            member.workspaceName = name
            agents[member.id] = member
        }
        do {
            try await bridge.renameWorkspace(workspaceId, to: name)
        } catch {
            for member in previous where agents[member.id]?.workspaceName == name { agents[member.id] = member }
            throw error
        }
    }

    func addLabels(_ labels: [String: String], to agent: AgentSummary) async throws {
        try await mutatingBridge().addLabels(labels, to: agent.id)
    }

    /// Pins the conversation's workspace, the unit the daemon pins.
    func setPinned(_ pinned: Bool, _ agent: AgentSummary) async throws {
        guard let workspaceId = agent.workspaceId else { throw BridgeError.runtime("该会话没有工作区，无法置顶") }
        let bridge = try await mutatingBridge()
        let previous = pinnedAt[workspaceId]
        let optimistic = pinned ? Date.now.timeIntervalSince1970 * 1000 : nil
        pinnedAt[workspaceId] = optimistic
        do {
            try await bridge.setPinned(pinned, workspaceId: workspaceId)
        } catch {
            if pinnedAt[workspaceId] == optimistic { pinnedAt[workspaceId] = previous }
            // The daemon may have applied it; re-list so the pin set matches it again.
            Task { try? await bridge.listPins() }
            throw error
        }
    }

    func markRead(_ agent: AgentSummary) async throws {
        let bridge = try await mutatingBridge()
        markSeen(agent)
        try await bridge.markRead(agent.id)
    }

    /// Shows the conversation as seen at once, then clears its attention on the daemon: one clear
    /// per agent at a time, and never waited on past 5 s (a failed resume can leave it unanswered).
    private func clearAttention(_ agent: AgentSummary) async {
        markSeen(agent)
        guard !clearing.contains(agent.id), let bridge = try? await mutatingBridge() else { return }
        clearing.insert(agent.id)
        let work = Task { [weak self] in
            try? await bridge.markRead(agent.id)
            self?.clearing.remove(agent.id)
        }
        let timeout = Task { try? await Task.sleep(for: .seconds(5)) }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await work.value }
            group.addTask { await timeout.value }
            await group.next()
            timeout.cancel()
        }
    }

    private func markSeen(_ agent: AgentSummary) {
        guard seen.view(agent) else { return }
        seen.save(for: host.id)
        if let current = agents[agent.id] { agents[agent.id] = stamped(current) }
    }

    /// The daemon marks the workspace's latest finished conversation unread.
    func markUnread(_ agent: AgentSummary) async throws {
        guard let workspaceId = agent.workspaceId else { throw BridgeError.runtime("该会话没有工作区") }
        try await mutatingBridge().markUnread(workspaceId: workspaceId)
    }

    func set(_ setting: PaseoBridge.AgentSetting, to id: String, for agent: AgentSummary) async throws {
        try await mutatingBridge().set(setting, to: id, for: agent.id)
    }

    // MARK: - Terminals

    public func listTerminals(cwd: String, workspaceId: String?) async throws -> [TerminalInfo] {
        try await connectedBridge().listTerminals(cwd: cwd, workspaceId: workspaceId)
    }

    public func createTerminal(cwd: String, workspaceId: String?, rows: Int?, cols: Int?) async throws -> TerminalInfo {
        try await mutatingBridge().createTerminal(cwd: cwd, workspaceId: workspaceId, rows: rows, cols: cols)
    }

    public func killTerminal(_ terminalId: String) async throws {
        let bridge = try await mutatingBridge()
        try await bridge.killTerminal(terminalId)
        terminalConnections[terminalId]?.receive([.exit(nil)])
    }

    /// The live connection to a terminal (one per terminal; opening it again reuses it).
    public func terminalConnection(_ terminal: TerminalInfo) -> TerminalConnection {
        if let existing = terminalConnections[terminal.id] { return existing }
        let connection = TerminalConnection(terminal: terminal, session: self)
        terminalConnections[terminal.id] = connection
        return connection
    }

    /// Subscribes (again) with a restore; output arrives through the bridge's terminal channel.
    func attach(_ terminal: TerminalConnection) async {
        guard terminalConnections[terminal.id] === terminal else { return }
        guard connection == .connected, let bridge = try? await bridgeReady?.value else {
            terminal.connectionLost()
            return
        }
        terminal.attaching()
        do {
            try await bridge.attachTerminal(terminal.id, rows: terminal.size?.rows, cols: terminal.size?.cols)
            terminal.attached()
        } catch {
            guard terminalConnections[terminal.id] === terminal else { return }
            terminal.failed(error.localizedDescription)
        }
    }

    /// Leaves the terminal running on the host; only this device stops watching it.
    func detach(_ terminal: TerminalConnection) {
        guard terminalConnections[terminal.id] === terminal else { return }
        terminalConnections[terminal.id] = nil
        Task { await (try? await bridgeReady?.value)?.detachTerminal(terminal.id) }
    }

    func terminalInput(_ terminalId: String, _ text: String) {
        guard context.allowsMutations() else {
            record("info", "只读模式：已跳过 terminalInput")
            return
        }
        guard connection == .connected else { return }
        startedBridge?.terminalInput(terminalId, text)
    }

    func terminalResize(_ terminalId: String, rows: Int, cols: Int) {
        guard connection == .connected else { return }
        startedBridge?.terminalResize(terminalId, rows: rows, cols: cols)
    }

    func terminalEnded(_ terminal: TerminalConnection) {
        if terminalConnections[terminal.id] === terminal { terminalConnections[terminal.id] = nil }
    }

    // MARK: - Files (read only)

    public func listDirectory(cwd: String, path: String) async throws -> DirectoryListing {
        try await connectedBridge().listDirectory(cwd: cwd, path: path)
    }

    public func readFile(cwd: String, path: String, maxBytes: Int) async throws -> FileContent {
        try await connectedBridge().readFile(cwd: cwd, path: path, maxBytes: maxBytes)
    }

    public func downloadToken(cwd: String, path: String) async throws -> FileDownload {
        try await connectedBridge().downloadToken(cwd: cwd, path: path)
    }

    // MARK: - Push tokens

    func setDevicePushToken(_ token: String?) {
        let previous = devicePushToken
        devicePushToken = token
        guard token != previous else { return }
        if token == nil {
            pushStatus = .noToken
        } else if connection == .connected, let bridge = startedBridge {
            Task { await registerPushTokens(on: bridge) }
        } else {
            pushStatus = .waiting
        }
        if let previous, connection == .connected, let bridge = startedBridge {
            Task { try? await bridge.unregisterPushToken(previous) }
        }
    }

    public func refreshActivity(_ agentId: String) async {
        guard connection == .connected, let bridge = startedBridge else { return }
        try? await bridge.getAgentDetail(agentId)
    }

    /// A Live Activity's update token, kept until `removeActivityPushToken` (the activity ended).
    public func registerActivityPushToken(_ token: String) {
        guard activityPushTokens.insert(token).inserted else { return }
        guard connection == .connected, let bridge = startedBridge else { return }
        Task { try? await bridge.registerPushToken(token) }
    }

    public func removeActivityPushToken(_ token: String) {
        guard activityPushTokens.remove(token) != nil else { return }
        guard connection == .connected, let bridge = startedBridge else { return }
        Task { try? await bridge.unregisterPushToken(token) }
    }

    private func registerPushTokens(on bridge: PaseoBridge) async {
        if let token = devicePushToken {
            do {
                try await bridge.registerPushToken(token)
                if connection == .connected, token == devicePushToken { pushStatus = .sent(.now) }
            } catch {
                if connection == .connected, token == devicePushToken { pushStatus = .failed(error.localizedDescription) }
            }
        }
        for token in activityPushTokens where activityPushTokens.contains(token) {
            try? await bridge.registerPushToken(token)
        }
    }

    // MARK: - Overview (read only)

    public func hostOverview() async throws -> HostOverview {
        try await connectedBridge().hostOverview()
    }

    /// Provider quota usage (the 用量 page and the widget). `force` asks the daemon to re-read now.
    public func usageReports(force: Bool = false) async throws -> HostUsage {
        try await connectedBridge().usageReports(forceRefresh: force)
    }

    /// Where the file and terminal tabs can work on this host: its conversations' workspaces, newest first.
    public var recentPlaces: [WorkspacePlace] { WorkspacePlace.recent(agents.values, hostID: host.id) }

    #if DEBUG
    /// `-PaseoFlapConnection YES` (simulator only): the connection drops for `down` and comes back,
    /// over and over, as a flaky relay does; the bridge itself stays up.
    public func debugFlapConnection(down: Duration = .milliseconds(1200), up: Duration = .milliseconds(1500)) {
        Task { [weak self] in
            while let self, !self.stopped {
                try? await Task.sleep(for: up)
                guard self.connection == .connected else { continue }
                self.handle(.connection(status: "disconnected", error: "模拟抖动"))
                try? await Task.sleep(for: down)
                self.handle(.connection(status: "connected", error: nil))
            }
        }
    }
    #endif

    private func connectedBridge() async throws -> PaseoBridge {
        guard connection == .connected, let bridge = try await bridgeReady?.value else {
            throw BridgeError.runtime("未连接到 \(host.name)")
        }
        return bridge
    }

    /// The bridge for a daemon write. Read-only sessions refuse it, logging which call it was
    /// (设置 › 诊断) so an automated session shows what a gesture tried to change.
    private func mutatingBridge(_ action: String = #function) async throws -> PaseoBridge {
        guard context.allowsMutations() else {
            record("info", "只读模式：已跳过 \(action)")
            throw BridgeError.readOnly(action: action)
        }
        return try await connectedBridge()
    }
}

extension ContinuousClock.Instant {
    var elapsedMs: Int {
        let elapsed = ContinuousClock.now - self
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}

/// The first of several racing completions wins.
@MainActor private final class Once {
    private var done = false
    func claim() -> Bool {
        defer { done = true }
        return !done
    }
}
