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

    /// Connects (if needed) and answers, inside a background task (iOS gives about 30 s): connecting
    /// gets at most 20 s and everything 26 s; the daemon's confirmation gets what is left.
    ///
    /// A 正在提交… notification goes up first and is replaced by the outcome under the same id, so even
    /// if iOS suspends the app before a failure notice can be posted, the user is left with something
    /// that says to open the app, never with silence.
    static func handle(_ press: Press) async {
        let store = AppStore.app
        let pressedAt = ContinuousClock.now
        let state = UIApplication.shared.applicationState
        AnswerLog.record("按下", "\(press.answer.logName) · \(press.push.requestId.prefix(8)) · \(state == .active ? "前台" : "后台")")
        var finished = false
        func finish(_ failure: String?) {
            guard !finished else { return }
            finished = true
            if let failure {
                AnswerLog.record("结果", "未能提交：\(failure)")
                post(title: "未能提交", body: failureBody(failure, press: press), press: press, sound: true)
            } else {
                AnswerLog.record("结果", "已提交（\(pressedAt.elapsedMilliseconds) ms）")
                let center = UNUserNotificationCenter.current()
                center.removeDeliveredNotifications(withIdentifiers: [press.notificationID, progressID(press)])
            }
        }

        let backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "paseo.answer") {
            MainActor.assumeIsolated {
                AnswerLog.record("后台", "系统收回后台时间（\(pressedAt.elapsedMilliseconds) ms）")
                finish("后台时间用完")
            }
        }
        await postAndWait(title: "正在提交：\(press.answer.logName)", body: progressBody(press), press: press)
        do {
            try await store.answer(press.answer, to: press.push, of: press.target,
                                   connectWithin: .seconds(20), deadline: pressedAt + .seconds(26)) { stage, result in
                AnswerLog.record(stage, result)
            }
            finish(nil)
        } catch let failure as NotificationAnswer.Failure {
            finish(failure.message)
        } catch {
            finish(error.localizedDescription)
        }
        // Launched in the background just for this: don't leave route attempts behind (see I5).
        if UIApplication.shared.applicationState != .active { store.persist() }
        UIApplication.shared.endBackgroundTask(backgroundTask)
    }

    private static func progressID(_ press: Press) -> String { "paseo.answer.\(press.push.requestId)" }

    private static func progressBody(_ press: Press) -> String {
        let title = press.push.title.isEmpty ? "" : "\(press.push.title)\n"
        return "\(title)如果一直停在这里，点开处理。"
    }

    private static func failureBody(_ message: String, press: Press) -> String {
        press.push.title.isEmpty ? "\(message)。点开处理。" : "\(message)。点开处理：\(press.push.title)"
    }

    private static func content(title: String, body: String, press: Press, sound: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default } else { content.interruptionLevel = .passive }
        // Tapping opens the conversation (same `serverId` / `agentId`), through `PushCenter.open`.
        var userInfo: [String: String] = [:]
        userInfo["serverId"] = press.target.serverId
        userInfo["agentId"] = press.target.agentId
        userInfo["cwd"] = press.target.cwd
        userInfo["workspaceId"] = press.target.workspaceId
        content.userInfo = userInfo
        return content
    }

    /// Waits until the notification center has it: the app may be suspended right after.
    private static func postAndWait(title: String, body: String, press: Press) async {
        let request = UNNotificationRequest(identifier: progressID(press),
                                            content: content(title: title, body: body, press: press, sound: false), trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            AnswerLog.record("通知", "“正在提交”没有发出：\(error.localizedDescription)")
        }
    }

    /// Replaces 正在提交… (same id). Fire and forget: called from the expiration handler too.
    private static func post(title: String, body: String, press: Press, sound: Bool) {
        let request = UNNotificationRequest(identifier: progressID(press),
                                            content: content(title: title, body: body, press: press, sound: sound), trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { AnswerLog.record("通知", "“未能提交”没有发出：\(error.localizedDescription)") }
        }
    }
}

private extension ContinuousClock.Instant {
    var elapsedMilliseconds: Int {
        let elapsed = ContinuousClock.now - self
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
