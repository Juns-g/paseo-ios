import ActivityKit
import Observation
import PaseoCore
import PaseoLiveActivity
import SwiftUI
import UIKit
import UserNotifications

// Native push and Live Activities. Tokens go to every enabled host through the SDK's existing
// `register_push_token` (`apns:<env>:<hex>`, `apns-la:<env>:<activityId>:<hex>`), which the user's fork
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
        hasDeviceToken = true
        guard let environment else {
            registrationError = "这个安装包的描述文件没有推送权限"
            return
        }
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

// MARK: - Live Activities

/// One Live Activity per conversation this device started a turn in (a sent prompt or a new
/// conversation). It follows the conversation while the app runs; the daemon updates it by push
/// (its update token is registered with the conversation's host) when the app is suspended. It ends
/// when the turn finishes or fails, and stays on the lock screen a while.
@MainActor
final class LiveActivityCenter {
    static let shared = LiveActivityCenter()

    private weak var store: AppStore?
    private var activities: [AgentRef: Activity<AgentActivityAttributes>] = [:]
    private var tokens: [AgentRef: String] = [:]
    private var tokenTasks: [AgentRef: Task<Void, Never>] = [:]

    func start(store: AppStore) {
        self.store = store
        // Activities of an earlier launch keep going; pick them up by their attributes.
        for activity in Activity<AgentActivityAttributes>.activities {
            guard let hostID = UUID(uuidString: activity.attributes.hostID) else { continue }
            let ref = AgentRef(hostID: hostID, agentId: activity.attributes.agentId)
            if activity.activityState == .active || activity.activityState == .stale {
                track(activity, for: ref)
            }
        }
        store.onPromptSent = { [weak self] ref in self?.promptSent(ref) }
        store.onAgentsChanged = { [weak self] agents in self?.agentsChanged(agents) }
    }

    private func promptSent(_ ref: AgentRef) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled, let store else { return }
        let hostName = store.sessions[ref.hostID]?.host.name ?? ""
        let title = store.agent(ref)?.displayTitle ?? "新对话"
        let state = AgentActivityState(status: .running, agentTitle: title, hostName: hostName, updatedAt: Date.now.timeIntervalSince1970)
        if let activity = activities[ref], activity.activityState == .active {
            update(activity, ActivityContent(state: state, staleDate: nil))
            return
        }
        let attributes = AgentActivityAttributes(hostID: ref.hostID.uuidString, agentId: ref.agentId)
        let content = ActivityContent(state: state, staleDate: nil)
        // Push updates need the push entitlement; without it, a local-only activity still works.
        let activity = (try? Activity.request(attributes: attributes, content: content, pushType: .token))
            ?? (try? Activity.request(attributes: attributes, content: content, pushType: nil))
        if let activity { track(activity, for: ref) }
    }

    private func track(_ activity: Activity<AgentActivityAttributes>, for ref: AgentRef) {
        activities[ref] = activity
        tokenTasks[ref]?.cancel()
        nonisolated(unsafe) let watched = activity
        let activityId = activity.id
        tokenTasks[ref] = Task { [weak self] in
            for await token in watched.pushTokenUpdates {
                guard let self, let environment = PushCenter.shared.environment else { continue }
                let formatted = PushToken.liveActivity(token, activityId: activityId, environment: environment)
                if let old = self.tokens[ref], old != formatted { self.store?.sessions[ref.hostID]?.removeActivityPushToken(old) }
                self.tokens[ref] = formatted
                self.store?.sessions[ref.hostID]?.registerActivityPushToken(formatted)
            }
        }
    }

    private func agentsChanged(_ agents: [AgentSummary]) {
        guard !activities.isEmpty, let store else { return }
        for agent in agents {
            guard let ref = agent.ref, let activity = activities[ref] else { continue }
            let old = activity.content.state
            let state = AgentActivityState(agent: agent, hostName: store.sessions[ref.hostID]?.host.name ?? old.hostName, previous: old)
            guard state.differs(from: old) else { continue }
            let content = ActivityContent(state: state, staleDate: nil)
            if state.status.isFinal {
                finish(ref, with: content)
            } else {
                update(activity, content)
            }
        }
    }

    private func finish(_ ref: AgentRef, with content: ActivityContent<AgentActivityState>) {
        guard let activity = activities.removeValue(forKey: ref) else { return }
        tokenTasks.removeValue(forKey: ref)?.cancel()
        if let token = tokens.removeValue(forKey: ref) { store?.sessions[ref.hostID]?.removeActivityPushToken(token) }
        nonisolated(unsafe) let ending = activity
        Task { await ending.end(content, dismissalPolicy: .after(.now + 15 * 60)) }
    }

    /// `Activity` isn't Sendable; ActivityKit's own calls are thread-safe.
    private func update(_ activity: Activity<AgentActivityAttributes>, _ content: ActivityContent<AgentActivityState>) {
        nonisolated(unsafe) let target = activity
        Task { await target.update(content) }
    }
}
