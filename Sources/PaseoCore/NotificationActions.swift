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

        public var message: String {
            switch self {
            case .notPending: "这个请求已经不在等待中"
            case .unreachable(let reason): reason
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

extension AppStore {
    /// Answers a pending request from its notification, possibly with the app launched in the background:
    /// starts the hosts' sessions if the scene hasn't yet (each host keeps its one connection), waits until
    /// the target host is connected and lists the request, then responds as the in-app card does.
    public func answer(_ answer: NotificationAnswer, to push: PermissionPush, of target: PushTarget, within timeout: Duration) async throws {
        start()
        guard let serverId = target.serverId, let agentId = target.agentId,
              let hostID = hostID(forServerId: serverId), let session = sessions[hostID] else {
            throw NotificationAnswer.Failure.unreachable("找不到这台主机，或主机已停用")
        }
        // After a suspension the list (and even the socket) may be stale and miss a request that came in
        // meanwhile: keep reconnecting and looking until it shows up or time runs out.
        let deadline = ContinuousClock.now + timeout
        let request: PermissionRequest
        while true {
            session.reconnectIfNeeded()
            let live = session.connection == .connected && session.agentsAreLive
            if live, let pending = session.agents[agentId]?.pendingPermissions.first(where: { $0.id == push.requestId }) {
                request = pending
                break
            }
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                throw live ? NotificationAnswer.Failure.notPending
                    : NotificationAnswer.Failure.unreachable("没能连上“\(session.host.name)”")
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        let response = try answer.response(for: request, push: push).get()
        try await respond(to: request, of: AgentRef(hostID: hostID, agentId: agentId), response)
    }
}
