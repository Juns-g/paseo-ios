import Foundation

// Answering a permission or question from its push notification, without opening the app.
//
// Contract with the daemon (the user's fork, F3): beside `serverId`, `agentId`, `cwd`, `workspaceId` the
// APNs payload carries `permission: {requestId, kind: "approval"|"question", title, options?: [{id, label}]
// (≤ 4), allowsText?}`, and `aps.category` is `paseo.approval`, `paseo.question.<1-4>` or
// `paseo.question.text`. The categories (and their buttons) are registered by the app at launch.
//
// iOS registers a category's buttons ahead of time, with fixed identifiers and titles, so a button can't
// carry one push's option id or label. Option buttons therefore go by position (`opt:<index>`, 0-based,
// titled 选项 1…N); the answer is the option at that index of the live request (the payload's `options[].id`
// as a fallback), sent under the question's header like the in-app card does.

/// The `permission` object of a push payload.
public struct PermissionPush: Equatable, Sendable {
    public enum Kind: String, Sendable { case approval, question }

    public struct Option: Equatable, Sendable {
        /// The option's full text: what goes into the answer.
        public var id: String
        /// Up to 40 characters, for display.
        public var label: String
    }

    public var requestId: String
    public var kind: Kind
    public var title: String
    public var options: [Option]
    public var allowsText: Bool
    /// The answers key (the question's header), questions only.
    public var answerKey: String?

    public init?(userInfo: [AnyHashable: Any]) {
        guard let object = userInfo["permission"] as? [String: Any],
              let requestId = object["requestId"] as? String, !requestId.isEmpty,
              let kind = (object["kind"] as? String).flatMap(Kind.init(rawValue:)) else { return nil }
        self.requestId = requestId
        self.kind = kind
        title = object["title"] as? String ?? ""
        options = (object["options"] as? [[String: Any]] ?? []).compactMap { option in
            guard let label = option["label"] as? String else { return nil }
            return Option(id: (option["id"] as? String) ?? label, label: label)
        }
        allowsText = object["allowsText"] as? Bool ?? false
        answerKey = (object["answerKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// The notification categories the app registers, and their buttons.
public enum NotificationCategories {
    public static let approval = "paseo.approval"
    public static let questionText = "paseo.question.text"
    public static func question(options count: Int) -> String { "paseo.question.\(count)" }
    public static let maxOptions = 4

    public struct Action: Equatable, Sendable {
        public enum Style: Sendable { case normal, destructive, textInput }
        public var identifier: String
        public var title: String
        public var style: Style
    }

    public struct Category: Equatable, Sendable {
        public var identifier: String
        public var actions: [Action]
    }

    static let replyAction = Action(identifier: NotificationAnswer.replyIdentifier, title: "回复", style: .textInput)

    /// `paseo.approval` (批准 / 拒绝), `paseo.question.1`–`.4` (options, then 回复) and `paseo.question.text`.
    /// Every button requires an unlocked device; none opens the app.
    public static let all: [Category] = {
        var categories = [Category(identifier: approval, actions: [
            Action(identifier: NotificationAnswer.approveIdentifier, title: "批准", style: .normal),
            Action(identifier: NotificationAnswer.denyIdentifier, title: "拒绝", style: .destructive),
        ])]
        for count in 1...maxOptions {
            let options = (0..<count).map { index in
                Action(identifier: NotificationAnswer.optionIdentifier(index), title: "选项 \(index + 1)", style: .normal)
            }
            categories.append(Category(identifier: question(options: count), actions: options + [replyAction]))
        }
        categories.append(Category(identifier: questionText, actions: [replyAction]))
        return categories
    }()
}

/// The button a notification was answered with.
public enum NotificationAnswer: Equatable, Sendable {
    case approve
    case deny
    /// An option button, by position.
    case option(index: Int)
    case text(String)

    public static let approveIdentifier = "approve"
    public static let denyIdentifier = "deny"
    public static let replyIdentifier = "reply"
    static func optionIdentifier(_ index: Int) -> String { "opt:\(index)" }

    /// Nil for anything that isn't one of the app's buttons (a tap, a dismissal).
    public init?(actionIdentifier: String, userText: String?) {
        switch actionIdentifier {
        case Self.approveIdentifier: self = .approve
        case Self.denyIdentifier: self = .deny
        case Self.replyIdentifier:
            guard let text = userText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            self = .text(text)
        default:
            guard actionIdentifier.hasPrefix("opt:"), let index = Int(actionIdentifier.dropFirst(4)), index >= 0 else { return nil }
            self = .option(index: index)
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        /// The request is no longer pending (answered elsewhere, or the turn ended).
        case notPending
        /// The answer doesn't fit this request (several questions, no such option, …); answer it in the app.
        case needsApp(String)
        /// The host isn't here, or didn't connect in time.
        case unreachable(String)
        /// The daemon didn't take the answer: usually answered elsewhere already.
        case rejected(String)

        public var message: String {
            switch self {
            case .notPending: "这个请求已经不在等待中"
            case .unreachable(let reason): reason
            case .rejected(let reason): "提交没有成功（可能已在别处处理）：\(reason)"
            case .needsApp(let reason): reason
            }
        }
    }

    /// The response for the live request, built as the in-app card builds it: approval buttons use the
    /// request's own actions (`PermissionRequest.choices`, never the session-wide one), question answers go
    /// in `answers[header]` (sent as `updatedInput.answers`).
    public func response(for request: PermissionRequest, push: PermissionPush?) -> Result<PermissionResponse, Failure> {
        if request.kind == "question" {
            return questionResponse(request, push: push)
        }
        let choices = request.choices.filter { !$0.response.forSession }
        switch self {
        case .approve:
            let allow = choices.filter { $0.response.behavior == .allow }
            guard let choice = allow.first(where: { $0.style == .once || $0.style == .primary }) ?? allow.first else {
                return .failure(.needsApp("这个请求没有“批准”选项"))
            }
            return .success(choice.response)
        case .deny:
            guard var response = choices.first(where: { $0.response.behavior == .deny })?.response else {
                return .failure(.needsApp("这个请求没有“拒绝”选项"))
            }
            response.message = "Denied from notification"
            return .success(response)
        case .option, .text:
            return .failure(.needsApp("这个请求需要批准或拒绝"))
        }
    }

    private func questionResponse(_ request: PermissionRequest, push: PermissionPush?) -> Result<PermissionResponse, Failure> {
        guard let questions = request.questions, let question = questions.first else {
            return .failure(.needsApp("无法读取这个问题"))
        }
        guard questions.count == 1 else { return .failure(.needsApp("这个提问有 \(questions.count) 个问题，请在 App 里回答")) }
        switch self {
        case .approve, .deny:
            return .failure(.needsApp("这个提问需要选择答案"))
        case .option(let index):
            let label: String
            if question.options.indices.contains(index) {
                label = question.options[index].label
            } else if let options = push?.options, options.indices.contains(index) {
                label = options[index].id
            } else {
                return .failure(.needsApp("没有这个选项"))
            }
            return .success(PermissionResponse(behavior: .allow, answers: [question.header: label]))
        case .text(let text):
            return .success(PermissionResponse(behavior: .allow, answers: [question.header: text]))
        }
    }
}

extension NotificationAnswer {
    /// The response built from the push alone, for a request not listed on this connection yet (the list
    /// over a relay takes seconds). As agreed with the daemon side (F3): approve `{allow}`, deny
    /// `{deny, message}`, option i `answers[answerKey] = options[i].id` (the full text), reply
    /// `answers[answerKey] = text`. The bridge sends answers as `updatedInput.answers`.
    public func response(push: PermissionPush) -> Result<PermissionResponse, Failure> {
        switch (self, push.kind) {
        case (.approve, .approval):
            return .success(PermissionResponse(behavior: .allow))
        case (.deny, .approval):
            return .success(PermissionResponse(behavior: .deny, message: "Denied from notification"))
        case (.option(let index), .question):
            guard let key = push.answerKey else { return .failure(.needsApp("无法读取这个问题")) }
            guard push.options.indices.contains(index) else { return .failure(.needsApp("没有这个选项")) }
            return .success(PermissionResponse(behavior: .allow, answers: [key: push.options[index].id]))
        case (.text(let text), .question):
            guard let key = push.answerKey else { return .failure(.needsApp("无法读取这个问题")) }
            return .success(PermissionResponse(behavior: .allow, answers: [key: text]))
        case (.approve, .question), (.deny, .question):
            return .failure(.needsApp("这个提问需要选择答案"))
        case (.option, .approval), (.text, .approval):
            return .failure(.needsApp("这个请求需要批准或拒绝"))
        }
    }

    /// A short name for the log.
    public var logName: String {
        switch self {
        case .approve: "批准"
        case .deny: "拒绝"
        case .option(let index): "选项 \(index + 1)"
        case .text: "回复"
        }
    }
}

/// The last notification answers, stage by stage (设置 › 通知), to tell on a device where one stopped.
/// Never holds conversation content: stages, timings, hosts and short reasons only.
public struct AnswerLog: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public var id = UUID()
        public var date: Date
        public var stage: String
        public var result: String
    }

    public static let limit = 20
    public private(set) var entries: [Entry] = []

    public init(entries: [Entry] = []) {
        self.entries = Array(entries.suffix(Self.limit))
    }

    public mutating func append(_ stage: String, _ result: String, at date: Date = .now) {
        entries.append(Entry(date: date, stage: stage, result: result))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }

    static let key = "paseo.answerLog"

    public static func load(_ defaults: UserDefaults = .standard) -> AnswerLog {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(AnswerLog.self, from: $0) } ?? AnswerLog()
    }

    /// Appends one line and saves at once: the app may be suspended right after.
    public static func record(_ stage: String, _ result: String, _ defaults: UserDefaults = .standard) {
        var log = load(defaults)
        log.append(stage, result)
        if let data = try? JSONEncoder().encode(log) { defaults.set(data, forKey: key) }
    }
}

extension AppStore {
    /// Answers a pending request from its notification, possibly with the app launched in the background.
    ///
    /// - Starts the hosts' sessions if no scene has yet; the host keeps its one connection (a connect
    ///   already under way is joined, never restarted).
    /// - A connection that says connected but doesn't answer a ping (left over from before a suspension)
    ///   is replaced once.
    /// - Once connected it answers at once: with the listed request when the list has it (the in-app
    ///   card's response), else from the push alone.
    /// - `deadline` bounds everything; the daemon's confirmation gets what's left (at most 15 s).
    public func answer(_ answer: NotificationAnswer, to push: PermissionPush, of target: PushTarget,
                       connectWithin: Duration, deadline: ContinuousClock.Instant,
                       log: (_ stage: String, _ result: String) -> Void) async throws {
        answersInFlight += 1
        defer { answersInFlight -= 1 }
        let hadSessions = !sessions.isEmpty
        start()
        guard let serverId = target.serverId, let agentId = target.agentId,
              let hostID = hostID(forServerId: serverId), let session = sessions[hostID] else {
            throw NotificationAnswer.Failure.unreachable("找不到这台主机，或主机已停用")
        }
        let name = session.host.name
        let started = ContinuousClock.now
        log("连接", "\(name)：\(hadSessions ? "已在运行" : "刚启动")，\(session.connection.logName)，已发起 \(session.connectStarts) 次")

        if session.connection == .connected, !(await session.isResponsive(within: .seconds(3))) {
            log("连接", "\(name)：旧连接无响应，重连")
            session.reconnectNow()
        }
        let connectDeadline = min(deadline, started + connectWithin)
        var lastNudge = ContinuousClock.now - .seconds(10)
        while session.connection != .connected {
            guard ContinuousClock.now < connectDeadline, !Task.isCancelled else {
                log("连接", "\(name)：超时（\(started.elapsedMs) ms，\(session.connection.logName)，已发起 \(session.connectStarts) 次）")
                throw NotificationAnswer.Failure.unreachable("没能连上“\(name)”")
            }
            // Joins a connect under way; after a failed one, tries again at most every 4 s.
            if ContinuousClock.now - lastNudge >= .seconds(4) {
                session.reconnectIfNeeded()
                lastNudge = .now
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        log("连接", "\(name)：已连接（\(started.elapsedMs) ms，\(session.activeRoute?.title ?? "?")，已发起 \(session.connectStarts) 次）")

        let ref = AgentRef(hostID: hostID, agentId: agentId)
        let listed = session.agentsAreLive ? session.agents[agentId]?.pendingPermissions.first { $0.id == push.requestId } : nil
        let response = try (listed.map { answer.response(for: $0, push: push) } ?? answer.response(push: push)).get()
        let remaining = deadline - ContinuousClock.now
        let timeoutMs = max(2000, min(15000, Int(remaining.components.seconds * 1000) - 500))
        let sentAt = ContinuousClock.now
        do {
            try await respond(requestId: push.requestId, of: ref, response, timeoutMs: timeoutMs)
        } catch {
            log("提交", "失败（\(listed == nil ? "按推送" : "按列表")，\(sentAt.elapsedMs) ms）：\(error.localizedDescription)")
            throw NotificationAnswer.Failure.rejected(error.localizedDescription)
        }
        log("提交", "成功（\(listed == nil ? "按推送" : "按列表")，\(sentAt.elapsedMs) ms）")
    }
}

extension AppStore.Connection {
    var logName: String {
        switch self {
        case .idle: "未连接"
        case .connecting: "连接中"
        case .connected: "已连接"
        case .disconnected: "已断开"
        }
    }
}
