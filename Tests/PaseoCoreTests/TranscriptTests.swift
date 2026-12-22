import Foundation
import Testing
@testable import PaseoCore

private func parse(_ text: String, id: String = "m") -> [TranscriptRow] {
    var markdown = TranscriptMarkdown()
    markdown.update(id: id, text: text)
    return markdown.rows
}

@Test func markdownBlocksBecomeRows() {
    let rows = parse("""
    # Title

    Some **bold** and `code` with a [link](https://x.y).

    - one
    - two
      1. nested

    > quoted

    ```swift
    let a = 1
    let b = 2
    ```

    | A | B |
    | - | - |
    | 1 | 2 |

    ---
    """)
    #expect(rows.map(\.kind) == [.heading, .text, .list, .list, .list, .quote, .code, .code, .table, .table, .rule])
    #expect(rows[0].level == 1)
    #expect(rows[1].runs.map(\.text) == ["Some ", "bold", " and ", "code", " with a ", "link", "."])
    #expect(rows[1].runs[1].bold && rows[1].runs[3].code && rows[1].runs[5].link == "https://x.y")
    #expect(rows[2].presentation.marker == "•" && rows[4].presentation.marker == "1.")
    #expect(rows[4].presentation.listDepth == 2)
    #expect(rows[5].presentation.quoteDepth == 1)
    #expect(rows[6].plainText == "let a = 1" && rows[7].plainText == "let b = 2")
    #expect(rows[6].presentation.group == rows[7].presentation.group)
    #expect(rows[6].presentation.first && !rows[6].presentation.last && rows[7].presentation.last)
    #expect(rows[8].presentation.header && rows[8].cells.count == 2 && !rows[9].presentation.header)
    #expect(rows[9].cells.map { $0.map(\.text).joined() } == ["1", "2"])
    #expect(Set(rows.map(\.id)).count == rows.count)
}

@Test func streamingKeepsRowIdsAndMatchesAFullParse() {
    let full = "Intro paragraph.\n\n- a\n- b\n\n```\nline 1\nline 2\nline 3\n```\n\nClosing words here."
    var markdown = TranscriptMarkdown()
    var seen: [String: TranscriptRow] = [:]
    var index = full.startIndex
    while index < full.endIndex {
        index = full.index(index, offsetBy: 3, limitedBy: full.endIndex) ?? full.endIndex
        markdown.update(id: "m", text: String(full[..<index]))
        for row in markdown.rows { seen[row.id] = row }
    }
    #expect(markdown.rows == parse(full))
    // The intro paragraph's id never changed while later blocks streamed in.
    #expect(markdown.rows.first?.id == parse("Intro").first?.id)
    // Code lines keep their ids as the fence grows.
    let codeIDs = markdown.rows.filter { $0.kind == .code }.map(\.id)
    #expect(codeIDs.count == 3)
    #expect(codeIDs.allSatisfy { seen[$0] != nil })
}

@Test func markdownReplacementReparsesEverything() {
    var markdown = TranscriptMarkdown()
    markdown.update(id: "m", text: "Hello\n\nWorld")
    markdown.update(id: "m", text: "Changed")
    #expect(markdown.rows.map(\.plainText) == ["Changed"])
}

private func row(_ seq: Int, _ kind: TimelineRow.Kind, _ text: String = "", time: Double? = nil, tool: ToolInfo? = nil) -> TimelineRow {
    TimelineRow(id: "r\(seq)", seq: seq, kind: kind, text: text, time: time ?? Double(seq) * 1000, tool: tool)
}

private let read = ToolInfo(name: "Read", kind: "read", status: "completed", summary: "a.swift", detail: "")

@Test func closedTurnShowsModelDurationAndFooter() {
    let rows = [row(1, .user, "hi", time: 0), row(2, .tool, tool: read), row(3, .assistant, "Done.", time: 93_000)]
    let items = TimelineGrouping.items(rows, isLatestTurnOpen: false)
    let projected = TranscriptProjector().rows(for: TranscriptInput(items: items, isRunning: false, model: "Opus 5.5"))
    #expect(projected.map(\.kind) == [.user, .fold, .text, .footer])
    #expect(projected[1].plainText == "Opus 5.5 · 用时 1分33秒")
    guard case .footer(let footer) = projected[3].action else { Issue.record("no footer"); return }
    #expect(footer.copyText == "Done.")
    #expect(footer.duration == 93)
}

@Test func replyOnlyTurnGetsANonExpandableHeadline() {
    let rows = [row(1, .user, "hi", time: 0), row(2, .assistant, "Hello", time: 4000)]
    let projected = TranscriptProjector().rows(for: TranscriptInput(items: TimelineGrouping.items(rows, isLatestTurnOpen: false),
                                                                    isRunning: false, model: "GPT-6.1 Sol"))
    #expect(projected.map(\.kind) == [.user, .fold, .text, .footer])
    #expect(projected[1].plainText == "GPT-6.1 Sol · 用时 4秒")
    #expect(projected[1].action.toggleID == nil)
}

@Test func liveTurnShowsOneLiveLineAndKeepsTheBlockID() {
    let running = ToolInfo(name: "Bash", kind: "shell", status: "running", summary: "git status", detail: "")
    let rows = [row(1, .user, "go"), row(2, .tool, tool: running)]
    let projector = TranscriptProjector()
    let live = projector.rows(for: TranscriptInput(items: TimelineGrouping.items(rows, isLatestTurnOpen: true), isRunning: true))
    #expect(live.map(\.kind) == [.user, .fold])
    guard case .fold(let fold) = live[1].action else { Issue.record("no fold"); return }
    #expect(fold.live && fold.label == "正在运行 git status" && fold.detail == "1 个工具")

    let waiting = projector.rows(for: TranscriptInput(items: TimelineGrouping.items(rows, isLatestTurnOpen: true), isRunning: true,
                                                      waiting: .approval("允许 Bash？")))
    #expect(waiting[1].plainText == "等待你的批准")

    let done = rows + [row(3, .assistant, "ok")]
    let closed = projector.rows(for: TranscriptInput(items: TimelineGrouping.items(done, isLatestTurnOpen: false), isRunning: false))
    #expect(closed[1].id == live[1].id)
}

@Test func runningTurnWithoutWorkShowsTheWaitingLine() {
    let rows = [row(1, .user, "go")]
    let projected = TranscriptProjector().rows(for: TranscriptInput(items: TimelineGrouping.items(rows, isLatestTurnOpen: true), isRunning: true))
    #expect(projected.last?.id == TranscriptProjector.liveID)
    #expect(projected.last?.plainText == "正在思考…")
}

@Test func openedFoldListsStepsAndStepsOpenToDetail() {
    let shell = ToolInfo(name: "Bash", kind: "shell", status: "completed", summary: "ls", detail: "a\nb\nc")
    let rows = [row(1, .user, "go"), row(2, .reasoning, "thinking"), row(3, .tool, tool: shell), row(4, .assistant, "ok")]
    let items = TimelineGrouping.items(rows, isLatestTurnOpen: false)
    let projector = TranscriptProjector()
    let opened = projector.rows(for: TranscriptInput(items: items, isRunning: false, flipped: ["work-r2"]))
    #expect(opened.map(\.kind) == [.user, .fold, .step, .step, .text, .footer])
    #expect(opened[2].presentation.foldRail && opened[2].presentation.foldBranch)
    #expect(opened[3].runs.map(\.text) == ["运行", " ls"])
    let detail = projector.rows(for: TranscriptInput(items: items, isRunning: false, flipped: ["work-r2", "work-r2/r3"]))
    #expect(detail.filter { $0.kind == .code }.map(\.plainText) == ["a", "b", "c"])
}

@Test func modelNamesAreShort() {
    #expect(ModelName.display("claude-opus-5-5") == "Opus 5.5")
    #expect(ModelName.display("custom:gateway:claude-opus-5-5") == "Opus 5.5")
    #expect(ModelName.display("openai-codex:gpt-6.1-sol") == "GPT-6.1 Sol")
    #expect(ModelName.display("gateway/gemini-3.8-flash-high") == "gateway/gemini-3.8-flash-high")
    #expect(ModelName.display("claude-sonnet-4-5-20250929") == "Sonnet 4.5")
    #expect(ModelName.display("") == nil)
}

@Test func tableRightAfterAParagraphStreamsWithoutDuplicates() {
    let full = "Intro line\n| a | b |\n| - | - |\n| 1 | 2 |\n| 3 | 4 |\n\nAfter.\r\nDone"
    var markdown = TranscriptMarkdown()
    var index = full.startIndex
    while index < full.endIndex {
        index = full.index(index, offsetBy: 2, limitedBy: full.endIndex) ?? full.endIndex
        markdown.update(id: "m", text: String(full[..<index]))
        #expect(Set(markdown.rows.map(\.id)).count == markdown.rows.count)
    }
    #expect(markdown.rows.map(\.kind) == parse(full).map(\.kind))
    #expect(markdown.rows.filter { $0.kind == .text }.map(\.plainText) == ["Intro line", "After.\nDone"])
    #expect(markdown.rows.filter { $0.kind == .table }.count == 3)
}

@Test func rowsKnowTheirSourceForSelection() {
    let shell = ToolInfo(name: "Bash", kind: "shell", status: "completed", summary: "ls", detail: "a\nb")
    let rows = [row(1, .user, "go"), row(2, .reasoning, "a long thought\nwith lines"), row(3, .tool, tool: shell), row(4, .assistant, "ok")]
    let items = TimelineGrouping.items(rows, isLatestTurnOpen: false)
    let projected = TranscriptProjector().rows(for: TranscriptInput(items: items, isRunning: false,
                                                                    flipped: ["work-r2", "work-r2/r2", "work-r2/r3"]))
    for row in projected where row.kind != .fold {
        #expect(row.source != nil, "\(row.id) has no source")
    }
    #expect(projected.first { $0.kind == .footer }?.source == "r4")
    #expect(projected.filter { $0.kind == .code }.allSatisfy { $0.source == "r3" })
}

@Test func leadingBlankLinesKeepTheFirstRowFlush() {
    let full = "\n\nHello there\n\n- a\n- b"
    var markdown = TranscriptMarkdown()
    for end in 1...full.count { markdown.update(id: "m", text: String(full.prefix(end))) }
    #expect(markdown.rows == parse(full))
    #expect(markdown.rows.first?.presentation.gap == 0)
}

@Test func aTurnThatEndedWithoutAReplyReadsAsStopped() {
    // A prompt, then stop before any output. The daemon keeps no marker.
    let rows = [row(1, .user, "hi", time: 0), row(2, .assistant, "hello", time: 1000), row(3, .user, "more", time: 10_000)]
    let items = TimelineGrouping.items(rows, isLatestTurnOpen: false)
    let stopped = TranscriptProjector().rows(for: TranscriptInput(items: items, isRunning: false, now: 20_000))
    #expect(stopped.last?.id == "r3:stopped")
    #expect(stopped.last?.plainText == "已停止")
    guard case .fold(let fold) = stopped.last?.action else { Issue.record("no fold"); return }
    #expect(fold.stopped && !fold.expandable)
    // Just sent, agent not running yet: no flash of "已停止".
    let fresh = TranscriptProjector().rows(for: TranscriptInput(items: items, isRunning: false, now: 11_000))
    #expect(fresh.last?.kind == .user)
    // While it runs there is the live line instead.
    let running = TranscriptProjector().rows(for: TranscriptInput(items: TimelineGrouping.items(rows, isLatestTurnOpen: true), isRunning: true, now: 20_000))
    #expect(running.last?.id == TranscriptProjector.liveID)
}

@Test func stoppedAfterSomeWorkLabelsTheFold() {
    let rows = [row(1, .user, "go", time: 0), row(2, .tool, tool: read)]
    let projected = TranscriptProjector().rows(for: TranscriptInput(items: TimelineGrouping.items(rows, isLatestTurnOpen: false), isRunning: false))
    #expect(projected.map(\.kind) == [.user, .fold])
    #expect(projected[1].plainText == "已停止 · 读取 1 个文件")
    // A failed turn shows its error, not "已停止".
    let failed = rows + [row(3, .error, "boom")]
    let withError = TranscriptProjector().rows(for: TranscriptInput(items: TimelineGrouping.items(failed, isLatestTurnOpen: false), isRunning: false))
    #expect(!withError.contains { $0.plainText.hasPrefix("已停止") })
}

@Test func aFailedAgentsSilentTurnIsNotCalledStopped() {
    let rows = [row(1, .user, "hi", time: 0)]
    let items = TimelineGrouping.items(rows, isLatestTurnOpen: false)
    let failed = TranscriptProjector().rows(for: TranscriptInput(items: items, isRunning: false, now: 60_000, latestTurnFailed: true))
    #expect(!failed.contains { $0.plainText == "已停止" })
    let settling = TranscriptProjector().rows(for: TranscriptInput(items: items, isRunning: false, now: 4_000))
    #expect(!settling.contains { $0.plainText == "已停止" })
}

@Test func routedModelPresentationPreservesFullIdentityAndSearch() {
    let first = ModelReference("custom-fixture:west/gpt-6")
    let other = ModelReference("custom-fixture:east/gpt-6")
    #expect(first.id != other.id && first.model == other.model)
    #expect(first.route == "west" && other.route == "east")
    #expect(ModelName.display(first.id) == "GPT-6")
    #expect(ModelReference("custom-fixture:west/vendor/model").model == "vendor/model")
    #expect(ModelReference("custom-fixture:west/vendor/model") != ModelReference("custom-fixture:west/other/model"))
    #expect(ModelReference.matches("east", id: other.id, label: "GPT 6"))
    #expect(!ModelReference.matches("east", id: first.id, label: "GPT 6"))
    #expect(ModelReference.matches("friendly alias", id: first.id, label: "GPT 6", aliases: ["Friendly Alias"]))
    #expect(ModelReference.mark(provider: "custom-fixture", model: first.id) == "codex")
    #expect(ModelReference.mark(provider: "custom-fixture", model: "route:gateway/claude-opus-5") == "claude")
    #expect(ModelReference.mark(provider: "custom-fixture", model: "route:gateway/gemini-3") == "gemini")
    #expect(ModelReference.mark(provider: "custom-fixture", baseProvider: "antigravity", model: first.id) == "antigravity")
    #expect(ModelReference.mark(provider: "custom-fixture", model: "alias", aliases: ["grok-4"]) == "grok")
}
