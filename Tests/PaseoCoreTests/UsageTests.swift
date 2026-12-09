import Foundation
import PaseoLiveActivity
import Testing
@testable import PaseoCore

// 用量 and the home-screen widget. The fixture follows a real `listUsageReports` reply from a 0.14 daemon
// (2026-12-09), with ids, account labels and icons replaced.

private let fixture = """
{"supported":true,"reports":[
 {"id":"magpie-a:default","account":{},"fetchedAt":"2026-12-09T06:49:24.091Z","sourceId":"magpie-a",
  "sourceLabel":"Claude · A 5x","icon":"<svg/>","report":{"status":"error","error":"Magpie: 未找到额度卡片"}},
 {"id":"magpie-b:default","account":{},"fetchedAt":"2026-12-09T06:49:24.091Z","sourceId":"magpie-b",
  "sourceLabel":"Claude · B 20x","report":{"status":"available","windows":[
   {"id":"five_hour","label":"5 hours","shortLabel":"5h","summary":true,"usedPct":5,"remainingPct":95,"resetsAt":"2026-12-09T08:00:00Z"},
   {"id":"weekly","label":"Weekly","shortLabel":"wk","summary":true,"usedPct":1,"remainingPct":99,"resetsAt":"2026-12-16T00:00:00Z"}],
   "details":[{"id":"read_at","label":"读取时间","value":"x"}]}},
 {"id":"codex:acct","account":{"label":"someone"},"fetchedAt":"2026-12-09T06:49:24.090Z","sourceId":"codex",
  "sourceLabel":"Codex","report":{"status":"available","planLabel":"pro","windows":[
   {"id":"weekly","label":"Weekly","shortLabel":"wk","summary":true,"usedPct":62,"remainingPct":38,
    "resetsAt":"2026-12-10T07:27:20.000Z","durationSeconds":604800,"tone":"ok"}],
   "balances":[{"id":"credits","label":"Credits","remaining":40872.3165555,"unit":"credits","tone":"ok"}]}},
 {"id":"grok:default","account":{},"fetchedAt":"2026-12-09T06:49:24.091Z","sourceId":"grok","sourceLabel":"Grok",
  "report":{"status":"available","windows":[]}},
 {"id":"cursor:acct","account":{},"fetchedAt":"2026-12-09T06:49:24.091Z","sourceId":"cursor","sourceLabel":"Cursor",
  "report":{"status":"available","windows":[
   {"id":"plan_usage","label":"Total","summary":true,"usedPct":0,"remainingPct":100,"resetsAt":"2026-12-10T18:24:08.170Z","tone":"ok"},
   {"id":"cursor_usage","label":"Cursor","usedPct":0,"remainingPct":100,"resetsAt":"2026-12-10T18:24:08.170Z","tone":"ok"}]}},
 {"id":"claude","account":{},"fetchedAt":"2026-12-09T06:49:24.091Z","sourceId":"claude","sourceLabel":"Claude",
  "report":{"status":"unavailable","problem":{"kind":"expired","expiresAt":"2026-12-01T00:00:00Z"}}}
]}
"""

private struct Reply: Decodable { var supported: Bool; var reports: [UsageReport] }

private func decoded() throws -> HostUsage {
    let reply = try JSONDecoder().decode(Reply.self, from: Data(fixture.utf8))
    return HostUsage(supported: reply.supported, reports: reply.reports, readAt: Date(timeIntervalSince1970: 1_000))
}

@Test func usageReportsDecodeFromTheDaemonsShape() throws {
    let usage = try decoded()
    #expect(usage.reports.count == 6)
    let codex = try #require(usage.reports.first { $0.sourceId == "codex" })
    #expect(codex.status == .available)
    #expect(codex.planLabel == "pro")
    #expect(codex.accountLabel == "someone")
    #expect(codex.windows.first?.usedPct == 62)
    #expect(codex.windows.first?.resetsAt == Date(timeIntervalSince1970: 1_796_887_640))
    #expect(codex.balances.first?.text == "剩余 40,872 点数")
    #expect(usage.reports[0].status == .error)
    #expect(usage.reports[0].problem == "Magpie: 未找到额度卡片")
    #expect(usage.reports[5].problem == "登录已过期")
    // Without fractional seconds too.
    #expect(usage.reports[1].windows[0].resetsAt == Date(timeIntervalSince1970: 1_796_803_200))
    // Accounts with data first, keeping the daemon's order.
    #expect(usage.sorted.map(\.sourceId) == ["magpie-b", "codex", "grok", "cursor", "magpie-a", "claude"])
}

@Test func usageProblemsAndUnknownStatusesRead() throws {
    let json = """
    [{"id":"a","account":{},"fetchedAt":"bad date","sourceId":"a","sourceLabel":"A",
      "report":{"status":"unavailable","problem":{"kind":"rejected","status":401}}},
     {"id":"b","account":{"label":""},"fetchedAt":"2026-12-09T06:49:24Z","sourceId":"b","sourceLabel":"B",
      "report":{"status":"unavailable","problem":{"kind":"no_quota","detail":"没有套餐"}}},
     {"id":"c","account":{},"fetchedAt":"2026-12-09T06:49:24Z","sourceId":"c","sourceLabel":"C",
      "report":{"status":"something-new"}}]
    """
    let reports = try JSONDecoder().decode([UsageReport].self, from: Data(json.utf8))
    #expect(reports[0].problem == "被服务商拒绝（HTTP 401）")
    #expect(reports[0].fetchedAt == nil)
    #expect(reports[1].problem == "没有套餐")
    #expect(reports[1].accountLabel == nil)
    #expect(reports[2].status == .error)
}

@Test func usedShareComesFromUsedOrRemainingAndIsClamped() {
    #expect(UsageWindow(id: "w", label: "W", usedPct: 62).usedFraction == 0.62)
    #expect(UsageWindow(id: "w", label: "W", remainingPct: 30).usedFraction == 0.7)
    #expect(UsageWindow(id: "w", label: "W", usedPct: 140).usedFraction == 1)
    #expect(UsageWindow(id: "w", label: "W", usedPct: -3).usedFraction == 0)
    #expect(UsageWindow(id: "w", label: "W").usedFraction == nil)
    #expect(UsageWindow(id: "five_hour", label: "5 hours", shortLabel: "5h").displayLabel == "5 小时")
    #expect(UsageWindow(id: "weekly", label: "Weekly").compactLabel == "周")
    #expect(UsageWindow(id: "plan_usage", label: "Total").displayLabel == "总计")
}

@Test func theWidgetShowsEachProvidersTightestWindowMostUsedFirst() throws {
    let meters = try decoded().meters(limit: 3)
    // Grok has no windows, the errors have no data; Claude B's tightest is its 5 hours (5 %), not weekly (1 %).
    #expect(meters.map(\.report.sourceId) == ["codex", "magpie-b", "cursor"])
    #expect(meters[1].window.id == "five_hour")
    // Cursor's non-summary window is not considered.
    #expect(meters[2].window.id == "plan_usage")
}

@Test func resetTimesReadAsTimeLeft() {
    let now = Date(timeIntervalSince1970: 0)
    #expect(UsageResetText.string(nil, now: now) == nil)
    #expect(UsageResetText.string(now - 10, now: now) == "即将重置")
    #expect(UsageResetText.string(now + 45 * 60, now: now) == "45 分钟后重置")
    #expect(UsageResetText.string(now + 3 * 3600, now: now) == "3 小时后重置")
    #expect(UsageResetText.string(now + 2 * 3600 + 15 * 60 + 30, now: now) == "2 小时 15 分后重置")
    #expect(UsageResetText.string(now + 26 * 3600, now: now) == "1 天 2 小时后重置")
    #expect(UsageResetText.string(now + 6 * 86_400 + 5 * 3600, now: now) == "6 天后重置")
}

@Test func hostUsageSurvivesTheDiskCacheEncoding() throws {
    let usage = try decoded()
    let again = try JSONDecoder().decode(HostUsage.self, from: JSONEncoder().encode(usage))
    #expect(again == usage)
}

private func agent(_ id: String, host: UUID, running: Bool = false, waiting: Bool = false, archived: Bool = false,
                   updated: Double) -> AgentSummary {
    AgentSummary(
        id: id, title: "T \(id)", provider: "claude", model: nil, cwd: "/", projectKey: "p", projectName: "P",
        workspaceName: nil, status: running ? "running" : "idle", bucket: running ? .running : .done, createdAt: 0,
        updatedAt: updated, lastUserMessageAt: nil, lastError: nil, archivedAt: archived ? 1 : nil, workspaceId: nil,
        branch: nil, labels: [:], parentAgentId: nil, attentionReason: nil, modeId: nil, modes: [], thinkingOptionId: nil,
        contextUsedTokens: nil, contextMaxTokens: nil,
        pendingPermissions: waiting ? [PermissionRequest(id: "r", kind: "tool", title: "Allow?", actions: [])] : [],
        hostID: host)
}

@Test func widgetSnapshotCountsAcrossHostsAndOpensWaitingFirst() throws {
    let h1 = UUID(), h2 = UUID()
    let agents = [
        agent("run-old", host: h1, running: true, updated: 10),
        agent("run-new", host: h2, running: true, updated: 30),
        agent("ask", host: h2, running: true, waiting: true, updated: 5),
        agent("idle", host: h1, updated: 50),
        agent("gone", host: h1, running: true, archived: true, updated: 60),
    ]
    let snapshot = WidgetSnapshot(agents: agents, usage: try decoded(), now: Date(timeIntervalSince1970: 2_000))
    #expect(snapshot.running == 2)
    #expect(snapshot.waiting == 1)
    #expect(snapshot.conversations.map(\.agentId) == ["ask", "run-new", "run-old"])
    #expect(snapshot.tapURL == AgentLink.url(hostID: h2.uuidString, agentId: "ask"))
    #expect(snapshot.meters.map(\.name) == ["Codex", "Claude · B 20x", "Cursor"])
    #expect(snapshot.meters[0].percentText == "62%")
    #expect(snapshot.meters[0].window == "周")
    #expect(snapshot.usageReadAt == Date(timeIntervalSince1970: 1_000))

    let empty = WidgetSnapshot(agents: [], usage: nil)
    #expect(empty.tapURL.absoluteString == "paseo://open")
    #expect(empty.meters.isEmpty)
}

@Test func widgetSnapshotRoundTripsAndOnlyReportsRealChanges() throws {
    let suite = "paseo.tests.widget.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = WidgetSnapshot(running: 1, waiting: 0,
                               conversations: [.init(hostID: "h", agentId: "a", title: "T", waiting: false)],
                               meters: [.init(name: "Codex", window: "周", used: 0.62, resetsAt: Date(timeIntervalSince1970: 9))],
                               usageReadAt: nil, updatedAt: Date(timeIntervalSince1970: 1))
    #expect(WidgetSnapshot.load(from: defaults) == nil)
    #expect(first.save(to: defaults))
    #expect(WidgetSnapshot.load(from: defaults) == first)
    var later = first
    later.updatedAt = Date(timeIntervalSince1970: 100)
    #expect(!later.save(to: defaults))          // only the stamp moved: no widget reload
    later.waiting = 1
    #expect(later.save(to: defaults))
    #expect(WidgetSnapshot.load(from: defaults)?.waiting == 1)
    #expect(WidgetSnapshot.decode(Data("{}".utf8)) == nil)
}
