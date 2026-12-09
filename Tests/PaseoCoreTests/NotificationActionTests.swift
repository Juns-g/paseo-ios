import Foundation
import Testing
@testable import PaseoCore

private func payload(_ permission: [String: Any]?) -> [AnyHashable: Any] {
    var info: [AnyHashable: Any] = ["aps": ["category": "paseo.question.2"], "serverId": "srv", "agentId": "a1"]
    if let permission { info["permission"] = permission }
    return info
}

@Test func permissionPushParsesTheF3Contract() throws {
    let push = try #require(PermissionPush(userInfo: payload([
        "requestId": "r1", "kind": "question", "title": "用哪个数据库？",
        "options": [["id": "Postgres", "label": "Postgres"], ["id": "SQLite", "label": "SQLite"]], "allowsText": true,
        "answerKey": "数据库",
    ])))
    #expect(push.requestId == "r1")
    #expect(push.kind == .question)
    #expect(push.title == "用哪个数据库？")
    #expect(push.options.map(\.label) == ["Postgres", "SQLite"])
    #expect(push.options.map(\.id) == ["Postgres", "SQLite"])
    #expect(push.allowsText)
    #expect(push.answerKey == "数据库")

    let approval = try #require(PermissionPush(userInfo: payload(["requestId": "r2", "kind": "approval", "title": "Bash"])))
    #expect(approval.kind == .approval && approval.options.isEmpty && !approval.allowsText && approval.answerKey == nil)

    // Ordinary pushes (finished, error) and malformed objects aren't answerable.
    #expect(PermissionPush(userInfo: payload(nil)) == nil)
    #expect(PermissionPush(userInfo: payload(["requestId": "", "kind": "approval"])) == nil)
    #expect(PermissionPush(userInfo: payload(["requestId": "r3", "kind": "plan"])) == nil)
}

@Test func categoriesMatchTheContract() {
    let byID = Dictionary(uniqueKeysWithValues: NotificationCategories.all.map { ($0.identifier, $0) })
    #expect(Set(byID.keys) == ["paseo.approval", "paseo.question.1", "paseo.question.2", "paseo.question.3",
                               "paseo.question.4", "paseo.question.text"])
    #expect(byID["paseo.approval"]?.actions.map(\.identifier) == ["approve", "deny"])
    #expect(byID["paseo.approval"]?.actions.last?.style == .destructive)
    #expect(byID["paseo.question.3"]?.actions.map(\.identifier) == ["opt:0", "opt:1", "opt:2", "reply"])
    #expect(byID["paseo.question.3"]?.actions.map(\.title) == ["选项 1", "选项 2", "选项 3", "回复"])
    #expect(byID["paseo.question.text"]?.actions.map(\.identifier) == ["reply"])
    #expect(byID["paseo.question.text"]?.actions.first?.style == .textInput)
    #expect(NotificationCategories.question(options: 4) == "paseo.question.4")
}

@Test func actionIdentifiersBecomeAnswers() {
    #expect(NotificationAnswer(actionIdentifier: "approve", userText: nil) == .approve)
    #expect(NotificationAnswer(actionIdentifier: "deny", userText: nil) == .deny)
    #expect(NotificationAnswer(actionIdentifier: "opt:2", userText: nil) == .option(index: 2))
    #expect(NotificationAnswer(actionIdentifier: "reply", userText: "  用 SQLite \n") == .text("用 SQLite"))
    // An empty reply, a plain tap, a dismissal or junk are not answers.
    #expect(NotificationAnswer(actionIdentifier: "reply", userText: "   ") == nil)
    #expect(NotificationAnswer(actionIdentifier: "com.apple.UNNotificationDefaultActionIdentifier", userText: nil) == nil)
    #expect(NotificationAnswer(actionIdentifier: "com.apple.UNNotificationDismissActionIdentifier", userText: nil) == nil)
    #expect(NotificationAnswer(actionIdentifier: "opt:x", userText: nil) == nil)
    #expect(NotificationAnswer(actionIdentifier: "opt:-1", userText: nil) == nil)
}

@Test func approvalAnswersUseTheRequestsOwnActions() throws {
    // No daemon actions: the card's reject / accept, never 本次会话允许.
    let plain = PermissionRequest(id: "r", kind: "tool", title: "Bash", canAllowForSession: true)
    #expect(try NotificationAnswer.approve.response(for: plain, push: nil).get()
        == PermissionResponse(behavior: .allow, actionId: "accept"))
    #expect(try NotificationAnswer.deny.response(for: plain, push: nil).get()
        == PermissionResponse(behavior: .deny, actionId: "reject", message: "Denied from notification"))

    // Daemon actions: approve picks the one-time / primary allow, deny the deny action.
    let actions = PermissionRequest(id: "r", kind: "plan", title: "Plan", actions: [
        PermissionAction(id: "dismiss", label: "Keep planning", behavior: .deny, intent: "dismiss"),
        PermissionAction(id: "other", label: "Other", behavior: .allow),
        PermissionAction(id: "implement", label: "Implement", behavior: .allow, variant: "primary", intent: "implement"),
    ])
    #expect(try NotificationAnswer.approve.response(for: actions, push: nil).get()
        == PermissionResponse(behavior: .allow, actionId: "implement"))
    #expect(try NotificationAnswer.deny.response(for: actions, push: nil).get()
        == PermissionResponse(behavior: .deny, actionId: "dismiss", message: "Denied from notification"))

    #expect(NotificationAnswer.text("ok").response(for: plain, push: nil) == .failure(.needsApp("这个请求需要批准或拒绝")))
    let allowOnly = PermissionRequest(id: "r", kind: "mode", title: "Mode", actions: [PermissionAction(id: "go", label: "Go", behavior: .allow)])
    guard case .failure(.needsApp) = NotificationAnswer.deny.response(for: allowOnly, push: nil) else {
        Issue.record("deny without a deny action must go to the app")
        return
    }
}

@Test func questionAnswersGoUnderTheHeader() throws {
    let question = PermissionQuestion(header: "数据库", question: "用哪个？", options: [
        .init(label: "Postgres (recommended for production workloads)"), .init(label: "SQLite"),
    ], allowOther: true)
    let request = PermissionRequest(id: "r", kind: "question", title: "Question", questions: [question])
    let push = PermissionPush(userInfo: payload([
        "requestId": "r", "kind": "question", "title": "用哪个？",
        "options": [["id": "Postgres (recommended for production workloads)", "label": "Postgres (recommended for…"],
                    ["id": "SQLite", "label": "SQLite"], ["id": "MySQL", "label": "MySQL"]],
        "answerKey": "数据库",
    ]))

    // The live request's full label, not the payload's clipped one.
    #expect(try NotificationAnswer.option(index: 0).response(for: request, push: push).get()
        == PermissionResponse(behavior: .allow, answers: ["数据库": "Postgres (recommended for production workloads)"]))
    #expect(try NotificationAnswer.text("都不要").response(for: request, push: push).get()
        == PermissionResponse(behavior: .allow, answers: ["数据库": "都不要"]))
    // Past the live options, the payload's full `id` (never the clipped label).
    #expect(try NotificationAnswer.option(index: 2).response(for: request, push: push).get()
        == PermissionResponse(behavior: .allow, answers: ["数据库": "MySQL"]))
    #expect(NotificationAnswer.option(index: 5).response(for: request, push: push) == .failure(.needsApp("没有这个选项")))
    guard case .failure(.needsApp) = NotificationAnswer.approve.response(for: request, push: push) else {
        Issue.record("approve can't answer a question")
        return
    }

    // Several questions can't be answered from one button.
    let two = PermissionRequest(id: "r", kind: "question", title: "Q", questions: [question, question])
    guard case .failure(.needsApp) = NotificationAnswer.option(index: 0).response(for: two, push: push) else {
        Issue.record("multi-question requests go to the app")
        return
    }
}
