import Foundation
import Testing
@testable import PaseoCore

private func row(_ seq: Int, _ kind: TimelineRow.Kind, time: Double? = nil, tool: String? = nil, path: String? = nil, turn: String? = nil) -> TimelineRow {
    TimelineRow(
        id: String(seq), seq: seq, kind: kind, text: "\(kind)", time: time ?? Double(seq) * 1000,
        tool: tool.map { ToolInfo(name: $0, kind: $0, status: "completed", summary: path ?? $0, detail: "", path: path) },
        turnId: turn)
}

private func shape(_ items: [TimelineItem]) -> [String] {
    items.map {
        switch $0 {
        case .row(let row): "\(row.kind)"
        case .work(let block): "work(\(block.rows.map(\.id).joined(separator: ",")))\(block.isLive ? "*" : "")"
        }
    }
}

@Test func closedTurnFoldsEverythingBeforeTheFinalReply() {
    let rows = [
        row(1, .user), row(2, .reasoning), row(3, .tool, tool: "read", path: "a"),
        row(4, .assistant), row(5, .tool, tool: "edit", path: "a"), row(6, .assistant),
    ]
    let items = TimelineGrouping.items(rows, isLatestTurnOpen: false)
    #expect(shape(items) == ["user", "work(2,3,4,5)", "assistant"])
    guard case .work(let block) = items[1] else { Issue.record("expected a block"); return }
    #expect(block.id == "work-2")
    #expect(block.summary.label == "编辑 1 个文件、读取 1 个文件")
    #expect(block.start == 1000 && block.end == 5000)
}

@Test func openTurnKeepsInterimMessagesAndMarksTheTrailingBlockLive() {
    let rows = [row(1, .user), row(2, .tool, tool: "shell"), row(3, .assistant), row(4, .reasoning), row(5, .tool, tool: "shell")]
    #expect(shape(TimelineGrouping.items(rows, isLatestTurnOpen: true)) == ["user", "work(2)", "assistant", "work(4,5)*"])
    // Once the reply streams, the block before it is no longer in progress.
    let replying = rows + [row(6, .assistant)]
    #expect(shape(TimelineGrouping.items(replying, isLatestTurnOpen: true)) == ["user", "work(2)", "assistant", "work(4,5)", "assistant"])
}

@Test func blockIdSurvivesTheTurnClosing() {
    let rows = [row(1, .user), row(2, .tool, tool: "shell"), row(3, .assistant), row(4, .tool, tool: "shell"), row(5, .assistant)]
    let open = TimelineGrouping.items(rows, isLatestTurnOpen: true)
    let closed = TimelineGrouping.items(rows, isLatestTurnOpen: false)
    #expect(open[1].id == "work-2")
    #expect(shape(closed) == ["user", "work(2,3,4)", "assistant"])
    #expect(closed[1].id == "work-2")
}

@Test func errorsAndNoticesStayVisibleAndSplitBlocks() {
    let rows = [row(1, .user), row(2, .tool, tool: "shell"), row(3, .notice), row(4, .tool, tool: "shell"), row(5, .error), row(6, .assistant)]
    #expect(shape(TimelineGrouping.items(rows, isLatestTurnOpen: false)) == ["user", "work(2)", "notice", "work(4)", "error", "assistant"])
}

@Test func plainExchangesAreNotFolded() {
    let rows = [row(1, .user), row(2, .assistant), row(3, .assistant), row(4, .user), row(5, .assistant)]
    #expect(shape(TimelineGrouping.items(rows, isLatestTurnOpen: false)) == ["user", "assistant", "assistant", "user", "assistant"])
}

@Test func turnIdsSplitTurnsWithoutAPrompt() {
    // A system-triggered turn (no user row) still folds on its own.
    let rows = [
        row(1, .user, turn: "a"), row(2, .tool, tool: "shell", turn: "a"), row(3, .assistant, turn: "a"),
        row(4, .tool, tool: "search", turn: "b"), row(5, .assistant, turn: "b"),
    ]
    #expect(shape(TimelineGrouping.items(rows, isLatestTurnOpen: false)) == ["user", "work(2)", "assistant", "work(4)", "assistant"])
}

@Test func compactTimeUsesShortChinese() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 23, minute: 47))!
    func ago(_ seconds: Double) -> String { CompactTime.string(for: now.addingTimeInterval(-seconds), now: now, calendar: calendar) }
    #expect(ago(20) == "刚刚")
    #expect(ago(7 * 60) == "7分钟前")
    #expect(ago(5 * 3600) == "18:47")
    #expect(ago(24 * 3600) == "昨天")
    #expect(ago(3 * 24 * 3600) == "周一")
    #expect(ago(30 * 24 * 3600) == "9月29日")
    #expect(ago(400 * 24 * 3600) == "2025/9/24")
    #expect(CompactTime.duration(38) == "38秒")
    #expect(CompactTime.duration(252) == "4分12秒")
    #expect(CompactTime.duration(3900) == "1小时5分")
}
