// Adapted from monocode/mobile/src/features/sessions/sessionError.ts (MIT, Copyright (c) 2026 Nick)
// and paseo/packages/app/src/components/question-form-card-core.ts (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra).
import Foundation
import Testing
@testable import PaseoCore

private let shanghai: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar
}()

/// 2026-10-30 16:30 in Shanghai (08:30 UTC).
private let now = Date(timeIntervalSince1970: 1_793_349_000)

private func classify(_ text: String) -> SessionErrorInfo {
    SessionError.classify(text, now: now, calendar: shanghai)
}

// MARK: - Session errors

@Test func genericErrorKeepsItsText() {
    let info = classify("Connection reset by peer")
    #expect(info.kind == .generic)
    #expect(info.title == "无法继续")
    #expect(info.message == "Connection reset by peer")
    #expect(info.resetAt == nil)
}

@Test func emptyErrorGetsAPlainMessage() {
    let info = classify("  \n")
    #expect(info.kind == .generic)
    #expect(info.message == "智能体遇到了错误。")
}

@Test func removedAccountHasRecovery() {
    let info = classify("Failed: removed provider account abc")
    #expect(info.kind == .auth)
    #expect(info.title == "账号不可用")
    #expect(info.recovery != nil)
}

@Test func authErrorsAreRecognised() {
    #expect(classify("Invalid API key · Please run /login").kind == .auth)
    #expect(classify("401 Unauthorized").kind == .auth)
    #expect(classify("OAuth token has expired").kind == .auth)
}

@Test func usageLimitWithUnixReset() {
    let info = classify("Claude AI usage limit reached|1793361600")
    #expect(info.kind == .usageLimit)
    #expect(info.resetAt == Date(timeIntervalSince1970: 1_793_361_600))
    // 20:00 Shanghai, 3.5 hours after `now`.
    #expect(info.resetLine(now: now, calendar: shanghai) == "将于 20:00 重置 · 还有 3小时30分")
}

@Test func usageLimitWithMillisecondReset() {
    let info = classify("usage limit reached|1793361600000")
    #expect(info.resetAt == Date(timeIntervalSince1970: 1_793_361_600))
}

@Test func usageLimitWithRelativeReset() {
    let info = classify("You've hit your usage limit. Try again in 2 hours 27 minutes.")
    #expect(info.kind == .usageLimit)
    #expect(info.resetAt == now.addingTimeInterval(2 * 3600 + 27 * 60))
    #expect(classify("Rate limited by Claude. Try again in 38m.").resetAt == now.addingTimeInterval(38 * 60))
    #expect(classify("rate limit exceeded, retry after 1 day 2h").resetAt == now.addingTimeInterval(26 * 3600))
}

@Test func usageLimitWithClockResetToday() {
    // 7pm in Shanghai is still ahead of 16:30.
    let info = classify("You've hit your limit · resets 7pm (Asia/Shanghai)")
    #expect(info.kind == .usageLimit)
    #expect(info.resetAt == Date(timeIntervalSince1970: 1_793_358_000))
    #expect(info.resetLine(now: now, calendar: shanghai) == "将于 19:00 重置 · 还有 2小时30分")
}

@Test func clockTimeAlreadyPastMeansTomorrow() {
    let info = classify("5-hour limit reached ∙ resets 9:15 AM")
    #expect(info.resetAt == Date(timeIntervalSince1970: 1_793_409_300))
    #expect(info.resetLine(now: now, calendar: shanghai)?.hasPrefix("将于 10月31日 9:15 重置") == true)
}

@Test func clockTimeInAnotherZone() {
    // 7pm UTC is 03:00 the next day in Shanghai.
    let info = classify("usage limit reached, resets 7pm (UTC)")
    #expect(info.resetAt == Date(timeIntervalSince1970: 1_793_386_800))
}

@Test func clockTimeWithADate() {
    let info = classify("Weekly limit reached. Resets Nov 3, 10am")
    #expect(info.kind == .usageLimit)
    // 2026-11-03 10:00 Shanghai.
    #expect(info.resetAt == Date(timeIntervalSince1970: 1_793_671_200))
}

@Test func usageLimitWithoutResetTime() {
    let info = classify("429 Too Many Requests")
    #expect(info.kind == .usageLimit)
    #expect(info.resetAt == nil)
    #expect(info.resetLine(now: now, calendar: shanghai) == nil)
}

@Test func resetInThePastReadsAsReset() {
    let info = classify("usage limit reached|1793262000")
    #expect(info.resetLine(now: now, calendar: shanghai) == "额度应已重置")
}

@Test func remainingTimeFormats() {
    #expect(SessionError.remaining(20) == "不到 1 分")
    #expect(SessionError.remaining(38 * 60) == "38分")
    #expect(SessionError.remaining(2 * 3600) == "2小时")
    #expect(SessionError.remaining(26 * 3600 + 5 * 60) == "1天2小时")
}

// MARK: - Permission choices

private func request(kind: String = "tool", actions: [PermissionAction] = [], session: Bool = false) -> PermissionRequest {
    PermissionRequest(id: "r1", kind: kind, title: "Allow Write?", actions: actions, name: "Write", canAllowForSession: session)
}

@Test func toolRequestWithoutActionsOffersRejectAndAccept() {
    let choices = request().choices
    #expect(choices.map(\.title) == ["拒绝", "允许一次"])
    #expect(choices.map(\.response) == [
        PermissionResponse(behavior: .deny, actionId: "reject"),
        PermissionResponse(behavior: .allow, actionId: "accept"),
    ])
}

@Test func sessionAllowNeedsProviderSuggestions() {
    let choices = request(session: true).choices
    #expect(choices.map(\.title) == ["拒绝", "本次会话允许", "允许一次"])
    #expect(choices[1].response == PermissionResponse(behavior: .allow, actionId: "accept", forSession: true))
}

@Test func planActionsKeepTheirOwnIds() {
    let actions = [
        PermissionAction(id: "reject", label: "Reject", behavior: .deny, variant: "danger", intent: "dismiss"),
        PermissionAction(id: "implement", label: "Implement", behavior: .allow, variant: "primary", intent: "implement"),
        PermissionAction(id: "implement_resume", label: "Implement with Auto", behavior: .allow, variant: "secondary", intent: "implement_resume"),
    ]
    let choices = request(kind: "plan", actions: actions, session: true).choices
    #expect(choices.map(\.title) == ["拒绝", "执行方案", "以 Auto 执行"])
    #expect(choices.map(\.style) == [.deny, .primary, .secondary])
    #expect(choices[2].response == PermissionResponse(behavior: .allow, actionId: "implement_resume"))
}

@Test func planWithoutActionsDefaultsToImplement() {
    let choices = request(kind: "plan", session: true).choices
    #expect(choices.map(\.title) == ["拒绝", "执行方案"])
}

@Test func providerActionsOutsidePlansAreMapped() {
    let actions = [
        PermissionAction(id: "reject", label: "Reject", behavior: .deny),
        PermissionAction(id: "once", label: "Allow once", behavior: .allow),
        PermissionAction(id: "always", label: "Always allow", behavior: .allow),
    ]
    let choices = request(actions: actions).choices
    #expect(choices.map(\.title) == ["拒绝", "允许一次", "始终允许"])
    #expect(choices.map(\.style) == [.deny, .once, .secondary])
}

@Test func questionsHaveNoChoices() {
    #expect(request(kind: "question").choices.isEmpty)
}

// MARK: - Question answers

private let single = PermissionQuestion(header: "Card test", question: "Visible?", options: [
    .init(label: "Yes"), .init(label: "No"),
], allowOther: true)
private let multi = PermissionQuestion(header: "Parts", question: "Which?", options: [
    .init(label: "A"), .init(label: "B"), .init(label: "C"),
], multiSelect: true, allowOther: true)

@Test func singleSelectReplacesAndBuildsAnswer() {
    var form = QuestionForm([single])
    #expect(!form.isComplete)
    form.toggle(0, in: 0)
    form.toggle(1, in: 0)
    #expect(form.isComplete)
    #expect(form.answers() == ["Card test": "No"])
    // Tapping the chosen option again clears it.
    form.toggle(1, in: 0)
    #expect(!form.isComplete)
}

@Test func typedAnswerReplacesSingleSelection() {
    var form = QuestionForm([single])
    form.toggle(0, in: 0)
    form.setOther("  Maybe  ", for: 0)
    #expect(form.answers() == ["Card test": "Maybe"])
    form.toggle(1, in: 0)
    #expect(form.otherText(for: 0).isEmpty)
    #expect(form.answers() == ["Card test": "No"])
}

@Test func multiSelectJoinsLabelsAndTypedAnswer() {
    var form = QuestionForm([multi])
    form.toggle(2, in: 0)
    form.toggle(0, in: 0)
    #expect(form.answers() == ["Parts": "A, C"])
    form.setOther("D", for: 0)
    #expect(form.answers() == ["Parts": "A, C, D"])
    form.toggle(0, in: 0)
    #expect(form.answers() == ["Parts": "C, D"])
}

@Test func typedAnswerIsIgnoredWhenOtherIsNotAllowed() {
    let strict = PermissionQuestion(header: "Pick", question: "?", options: [.init(label: "X")])
    var form = QuestionForm([strict])
    form.setOther("nope", for: 0)
    #expect(!form.isAnswered(0))
    #expect(form.answers().isEmpty)
}

@Test func freeTextQuestionAndEmptyDismiss() {
    let free = PermissionQuestion(header: "Note", question: "Anything?", allowEmpty: true)
    var form = QuestionForm([free])
    #expect(form.isComplete)
    #expect(form.answers() == ["Note": ""])
    #expect(form.submitsEmptyOnDismiss)
    #expect(form.dismissal == PermissionResponse(behavior: .allow, answers: ["Note": ""]))
    form.setOther("hello", for: 0)
    #expect(form.answers() == ["Note": "hello"])
}

@Test func dismissingARequiredQuestionDenies() {
    let form = QuestionForm([single])
    #expect(form.dismissal == PermissionResponse(behavior: .deny, message: "Dismissed by user"))
    #expect(form.dismissLabel == "跳过")
    let custom = PermissionQuestion(header: "H", question: "Q", dismissLabel: "稍后")
    #expect(QuestionForm([custom]).dismissLabel == "稍后")
}

@Test func severalQuestionsAreAnsweredByHeader() {
    var form = QuestionForm([single, multi])
    form.toggle(0, in: 0)
    #expect(!form.isComplete)
    form.toggle(1, in: 1)
    #expect(form.isComplete)
    #expect(form.answers() == ["Card test": "Yes", "Parts": "B"])
    #expect(form.submission == PermissionResponse(behavior: .allow, answers: ["Card test": "Yes", "Parts": "B"]))
}
