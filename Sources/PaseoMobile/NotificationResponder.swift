import PaseoCore
import UIKit
import UserNotifications

extension AppStore {
    /// The app's one store. The scene uses it, and so does a notification button answered while the app
    /// was launched in the background (when no scene, and so no `.task`, has run). Sharing it keeps each
    /// host to a single connection.
    @MainActor static let app = AppStore(
        appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0")
}

/// Notification buttons for pending permissions and questions (批准 / 拒绝 / 选项 / 回复), answered without
/// opening the app. See `NotificationActions.swift` in PaseoCore for the payload contract and the mapping.
@MainActor
enum NotificationResponder {
    /// What a button press needs, read off the (non-Sendable) notification response.
    struct Press: Sendable {
        var answer: NotificationAnswer
        var push: PermissionPush
        var target: PushTarget
        var notificationID: String
    }

    /// Registered at launch, before any notification can be shown.
    nonisolated static var categories: Set<UNNotificationCategory> {
        Set(NotificationCategories.all.map { category in
            UNNotificationCategory(
                identifier: category.identifier,
                actions: category.actions.map(action),
                intentIdentifiers: [],
                options: [])
        })
    }

    private nonisolated static func action(_ spec: NotificationCategories.Action) -> UNNotificationAction {
        switch spec.style {
        case .normal:
            UNNotificationAction(identifier: spec.identifier, title: spec.title, options: [.authenticationRequired])
        case .destructive:
            UNNotificationAction(identifier: spec.identifier, title: spec.title, options: [.authenticationRequired, .destructive])
        case .textInput:
            UNTextInputNotificationAction(identifier: spec.identifier, title: spec.title, options: [.authenticationRequired],
                                          textInputButtonTitle: "发送", textInputPlaceholder: "回复…")
        }
    }

    /// Nil for a plain tap or a dismissal (those keep opening the conversation).
    nonisolated static func press(from response: UNNotificationResponse) -> Press? {
        let userInfo = response.notification.request.content.userInfo
        let userText = (response as? UNTextInputNotificationResponse)?.userText
        guard let answer = NotificationAnswer(actionIdentifier: response.actionIdentifier, userText: userText),
              let push = PermissionPush(userInfo: userInfo) else { return nil }
        return Press(answer: answer, push: push, target: PushTarget(userInfo: userInfo),
                     notificationID: response.notification.request.identifier)
    }

    /// Connects (if needed) and answers, inside a background task: iOS gives about 30 s. Connecting is
    /// capped at 12 s and the daemon's confirmation at 15 s (`respondToPermissionAndWait`); if time runs
    /// out anyway, the expiration handler gives up. Any failure leaves a local notification that opens the
    /// conversation.
    static func handle(_ press: Press) async {
        let store = AppStore.app
        var reported = false
        func fail(_ message: String) {
            guard !reported else { return }
            reported = true
            postFailure(message, press: press)
        }

        let work = Task { @MainActor in
            try await store.answer(press.answer, to: press.push, of: press.target, within: .seconds(12))
        }
        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "paseo.answer") {
            MainActor.assumeIsolated {
                work.cancel()
                fail("时间不够，没能提交")
            }
        }
        do {
            try await work.value
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [press.notificationID])
        } catch let failure as NotificationAnswer.Failure {
            fail(failure.message)
        } catch {
            fail(error.localizedDescription)
        }
        // Launched in the background just for this: don't leave route attempts behind (see I5).
        if UIApplication.shared.applicationState != .active { store.persist() }
        UIApplication.shared.endBackgroundTask(backgroundTask)
    }

    /// "未能提交" with the reason; tapping it opens the conversation (same `serverId` / `agentId`).
    private static func postFailure(_ message: String, press: Press) {
        let content = UNMutableNotificationContent()
        content.title = "未能提交"
        content.body = press.push.title.isEmpty ? "\(message)。点开处理。" : "\(message)。点开处理：\(press.push.title)"
        content.sound = .default
        var userInfo: [String: String] = [:]
        userInfo["serverId"] = press.target.serverId
        userInfo["agentId"] = press.target.agentId
        userInfo["cwd"] = press.target.cwd
        userInfo["workspaceId"] = press.target.workspaceId
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: "paseo.answer-failed.\(press.push.requestId)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
