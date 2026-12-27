import ActivityKit
import Observation
import PaseoCore
import PaseoLiveActivity
import SwiftUI
import UIKit
import UserNotifications

// Native push and Live Activities. Tokens go to every enabled host through the SDK's existing
// `register_push_token` (`apns:<env>:<hex>`, `apns-la:<env>:<agentId>:<hex>`), which the user's fork
// of the daemon turns into APNs pushes. The build only gets a token once the App ID has the Push
// capability and the push entitlements file is wired in (README "Push"); until then registration fails
// with "no valid aps-environment", shown in 设置 › 通知.

/// The app delegate: APNs registration callbacks, and the notification delegate set before any
/// notification of a cold launch arrives.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = PushCenter.shared
        UNUserNotificationCenter.current().setNotificationCategories(NotificationResponder.categories)
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushCenter.shared.didRegister(deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushCenter.shared.didFailToRegister(error)
    }
}

@Observable @MainActor
final class PushCenter: NSObject {
    static let shared = PushCenter()

    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    /// Why APNs gave no token (typically the missing entitlement).
    private(set) var registrationError: String?
    private(set) var hasDeviceToken = false
    /// Sandbox for development-signed builds, production for TestFlight / App Store (see `PushEnvironment.detect`).
    let environment: PushEnvironment? = PushEnvironment.detect(provisioningProfile: Bundle.main
        .url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) })

    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private weak var router: Router?
    /// A tapped notification that arrived before the app was ready.
    @ObservationIgnored private var pending: PushTarget?

    func start(store: AppStore, router: Router) {
        self.store = store
        self.router = router
        Task {
            await refreshAuthorization()
            // Asked once, when there is a host to hear from.
            if authorization == .notDetermined, !store.hosts.isEmpty, !Self.isAutomated { await requestAuthorization() }
            if authorization == .authorized || authorization == .provisional || authorization == .ephemeral {
                UIApplication.shared.registerForRemoteNotifications()
            }
            if let pending { open(pending) }
        }
    }

    /// DEBUG screenshot runs (`-PaseoOpen …`) don't ask: the system alert would cover the screen.
    private static var isAutomated: Bool {
        #if DEBUG
        UserDefaults.standard.string(forKey: "PaseoOpen") != nil
        #else
        false
        #endif
    }

    func resume() {
        guard let store, !Self.isAutomated else { return }
        Task {
            await refreshAuthorization()
            if authorization == .authorized || authorization == .provisional || authorization == .ephemeral {
                if !hasDeviceToken { UIApplication.shared.registerForRemoteNotifications() }
            } else if authorization == .denied {
                hasDeviceToken = false
                store.setDevicePushToken(nil)
            }
        }
    }

    /// Only retire a delivered approval when a live update for that exact host + agent
    /// confirms its request has disappeared. Keep unrelated messages and newer requests.
    @ObservationIgnored private var pendingRequests: [AgentRef: Set<String>] = [:]
    @ObservationIgnored private var cleanup: Task<Void, Never>?
    func reconcile(_ agents: [AgentSummary]) {
        guard hasDeviceToken else { return }
        for agent in agents {
            guard let ref = agent.ref else { continue }
            pendingRequests[ref] = Set(agent.pendingPermissions.map(\.id))
        }
        guard cleanup == nil, !pendingRequests.isEmpty else { return }
        cleanup = Task {
            try? await Task.sleep(for: .milliseconds(500))
            let center = UNUserNotificationCenter.current()
            let delivered = await center.deliveredNotifications()
            let stale = delivered.compactMap { notification -> String? in
                let info = notification.request.content.userInfo
                let target = PushTarget(userInfo: info)
                guard let permission = PermissionPush(userInfo: info), let server = target.serverId,
                      let host = store?.hostID(forServerId: server), let agent = target.agentId,
                      let requests = pendingRequests[AgentRef(hostID: host, agentId: agent)],
                      !requests.contains(permission.requestId) else { return nil }
                return notification.request.identifier
            }
            if !stale.isEmpty { center.removeDeliveredNotifications(withIdentifiers: stale) }
            pendingRequests.removeAll()
            cleanup = nil
        }
    }

    func refreshAuthorization() async {
        authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refreshAuthorization()
        if authorization == .authorized || authorization == .provisional {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func didRegister(_ token: Data) {
        registrationError = nil
        guard let environment else {
            registrationError = "这个安装包的描述文件没有推送权限"
            return
        }
        hasDeviceToken = true
        store?.setDevicePushToken(PushToken.device(token, environment: environment))
    }

    func didFailToRegister(_ error: Error) {
        registrationError = error.localizedDescription
        hasDeviceToken = false
        store?.setDevicePushToken(nil)
    }

    /// Opens what a notification is about: its conversation on the host with that `serverId`.
    func open(_ target: PushTarget) {
        guard let store, let router else {
            pending = target
            return
        }
        pending = nil
        guard let serverId = target.serverId, let hostID = store.hostID(forServerId: serverId) else { return }
        if let agentId = target.agentId {
            router.open(AgentRef(hostID: hostID, agentId: agentId))
        } else if target.terminalId != nil {
            router.toolsHostID = hostID
            router.tab = .terminal
        }
    }
}

extension PushCenter: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        // 批准 / 拒绝 / 选项 / 回复 on a permission push: answered in place, the app stays closed.
        if let press = NotificationResponder.press(from: response) {
            await NotificationResponder.handle(press)
            return
        }
        let target = PushTarget(userInfo: response.notification.request.content.userInfo)
        await MainActor.run { PushCenter.shared.open(target) }
    }
}

// Give the cache, outstanding connection attempts and ActivityKit token registration a bounded
// handoff. No background modes, continuous execution or periodic background reconnects.
@MainActor final class BackgroundHandoff {
    private var task: Task<Void, Never>?
    private var identifier = UIBackgroundTaskIdentifier.invalid

    func begin(_ store: AppStore) {
        cancel()
        identifier = UIApplication.shared.beginBackgroundTask(withName: "paseo.handoff") { [weak self] in
            MainActor.assumeIsolated { self?.finish(store) }
        }
        store.persist(suspend: false)
        guard identifier != .invalid else { finish(store); return }
        task = Task { [weak self] in
            // Finish early on a quiet connection. A new Activity can take a few seconds to get a token.
            for _ in 0..<20 {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                if !LiveActivityCenter.shared.awaitingToken &&
                    !store.enabledSessions.contains(where: { $0.connection == .connecting }) { break }
            }
            self?.finish(store)
        }
    }

    private func finish(_ store: AppStore) {
        store.suspendAttempts()
        cancel()
    }

    func cancel() {
        task?.cancel()
        task = nil
        if identifier != .invalid { UIApplication.shared.endBackgroundTask(identifier) }
        identifier = .invalid
    }
}

// MARK: - Live Activities

@MainActor final class LiveActivityCenter {
    static let shared = LiveActivityCenter()
    private typealias AgentActivity = Activity<AgentActivityAttributes>
    private weak var store: AppStore?
    private var activities: [AgentRef: AgentActivity] = [:]
    private var tokens: [AgentRef: String] = [:]
    private var tokenTasks: [AgentRef: Task<Void, Never>] = [:]
    private var stateTasks: [AgentRef: Task<Void, Never>] = [:]
    private var dismissed: Set<AgentRef> = []
    private var firstState: [AgentRef: AgentSummary] = [:]

    var awaitingToken: Bool { activities.keys.contains { tokens[$0] == nil } }

    func start(store: AppStore) {
        self.store = store
        for activity in AgentActivity.activities where activity.activityState == .active || activity.activityState == .stale {
            guard let hostID = UUID(uuidString: activity.attributes.hostID) else { continue }
            let ref = AgentRef(hostID: hostID, agentId: activity.attributes.agentId)
            track(activity, for: ref)
        }
        store.onPromptSent = { [weak self] ref in self?.promptSent(ref) }
        store.onAgentsChanged = { [weak self] agents in
            self?.agentsChanged(agents)
            PushCenter.shared.reconcile(agents)
        }
    }

    /// Reconcile with the host, never a pre-suspension cache. This also repairs a missed APNs end.
    func resume() {
        for (ref, activity) in activities {
            if activity.activityState == .ended || activity.activityState == .dismissed {
                detach(ref)
                continue
            }
            if let token = activity.pushToken { register(token, for: ref) }
            Task { [weak self] in await self?.store?.sessions[ref.hostID]?.refreshActivity(ref.agentId) }
        }
    }

    /// Viewing ongoing work started elsewhere follows just this thread, never every host's list.
    func viewing(_ agent: AgentSummary) {
        guard let ref = agent.ref, activities[ref] == nil, !dismissed.contains(ref),
              let store, store.allowsMutations, UIApplication.shared.applicationState == .active,
              !agent.isArchived, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = AgentActivityState(agent: agent, hostName: store.sessions[ref.hostID]?.host.name ?? "")
        if !state.status.isFinal { request(ref, state) }
    }

    private func promptSent(_ ref: AgentRef) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, let store else { return }
        dismissed.remove(ref)
        let hostName = store.sessions[ref.hostID]?.host.name ?? ""
        let agent = store.agent(ref)
        // The previous turn's last idle snapshot can arrive just after the new send is accepted.
        if let agent, AgentActivityState(agent: agent, hostName: hostName).status.isFinal { firstState[ref] = agent }
        else { firstState[ref] = nil }
        let state = AgentActivityState(status: .running, agentTitle: agent?.displayTitle ?? "新对话",
                                       hostName: hostName, updatedAt: Date.now.timeIntervalSince1970)
        if let activity = activities[ref], activity.activityState == .active || activity.activityState == .stale {
            update(activity, state)
        } else {
            detach(ref, keepBaseline: true)
            request(ref, state)
        }
    }

    private func request(_ ref: AgentRef, _ state: AgentActivityState) {
        let attributes = AgentActivityAttributes(hostID: ref.hostID.uuidString, agentId: ref.agentId)
        let content = ActivityContent(state: state, staleDate: nil)
        let activity = (try? AgentActivity.request(attributes: attributes, content: content, pushType: .token))
            ?? (try? AgentActivity.request(attributes: attributes, content: content, pushType: nil))
        if let activity { track(activity, for: ref) }
        else { firstState[ref] = nil }
    }

    private func register(_ token: Data, for ref: AgentRef) {
        guard let environment = PushCenter.shared.environment, let session = store?.sessions[ref.hostID] else { return }
        let formatted = PushToken.liveActivity(token, for: ref, environment: environment)
        if let old = tokens[ref], old != formatted { session.removeActivityPushToken(old) }
        tokens[ref] = formatted
        session.registerActivityPushToken(formatted)
    }

    private func track(_ activity: AgentActivity, for ref: AgentRef) {
        if activities[ref]?.id == activity.id { return }
        if activities[ref] != nil { detach(ref) }
        activities[ref] = activity
        if let token = activity.pushToken { register(token, for: ref) }
        nonisolated(unsafe) let watched = activity
        let id = activity.id
        tokenTasks[ref] = Task { [weak self] in
            for await token in watched.pushTokenUpdates {
                guard !Task.isCancelled, let self, self.activities[ref]?.id == id else { return }
                self.register(token, for: ref)
            }
        }
        stateTasks[ref] = Task { [weak self] in
            for await state in watched.activityStateUpdates {
                guard !Task.isCancelled, let self, self.activities[ref]?.id == id else { return }
                if state == .ended || state == .dismissed {
                    if state == .dismissed { self.dismissed.insert(ref) }
                    self.detach(ref)
                    return
                }
            }
        }
    }

    private func agentsChanged(_ agents: [AgentSummary]) {
        guard let store, !activities.isEmpty || !dismissed.isEmpty else { return }
        for agent in agents {
            guard let ref = agent.ref, activities[ref] != nil || dismissed.contains(ref) else { continue }
            let state = AgentActivityState(agent: agent, hostName: store.sessions[ref.hostID]?.host.name ?? "",
                                           previous: activities[ref]?.content.state)
            if state.status.isFinal { dismissed.remove(ref) }
            guard let activity = activities[ref] else { continue }
            if let previous = firstState[ref], state.status.isFinal, agent.updatedAt <= previous.updatedAt,
               agent.lastUserMessageAt == previous.lastUserMessageAt, agent.status == previous.status { continue }
            firstState[ref] = nil
            guard state.differs(from: activity.content.state) else { continue }
            if state.status.isFinal {
                detach(ref)
                nonisolated(unsafe) let ending = activity
                let content = ActivityContent(state: state, staleDate: nil)
                Task { await ending.end(content, dismissalPolicy: .after(.now + 15 * 60)) }
            } else {
                update(activity, state)
            }
        }
    }

    private func detach(_ ref: AgentRef, keepBaseline: Bool = false) {
        activities[ref] = nil
        if !keepBaseline { firstState[ref] = nil }
        tokenTasks.removeValue(forKey: ref)?.cancel()
        stateTasks.removeValue(forKey: ref)?.cancel()
        if let token = tokens.removeValue(forKey: ref) { store?.sessions[ref.hostID]?.removeActivityPushToken(token) }
    }

    private func update(_ activity: AgentActivity, _ state: AgentActivityState) {
        nonisolated(unsafe) let target = activity
        Task { await target.update(ActivityContent(state: state, staleDate: nil)) }
    }
}
