// Adapted from paseo/packages/app/src/agent-stream/turn-collapse (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra).
import Foundation

/// What a stretch of agent work did, counted the way the official app's overview does.
public struct WorkSummary: Hashable, Sendable {
    public var thoughts = 0
    public var editedFiles = 0
    public var commands = 0
    public var readFiles = 0
    public var searches = 0
    public var otherTools = 0
    public var failedTools = 0
    public var messages = 0

    public init() {}

    /// "编辑 2 个文件、运行 3 条命令"; "已思考" for reasoning alone.
    public var label: String {
        let parts = [
            (editedFiles, "编辑 %d 个文件"),
            (commands, "运行 %d 条命令"),
            (readFiles, "读取 %d 个文件"),
            (searches, "搜索 %d 次"),
            (otherTools, "调用 %d 个工具"),
        ]
        .filter { $0.0 > 0 }
        .map { String(format: $0.1, $0.0) }
        if parts.isEmpty { return thoughts > 0 ? "已思考" : "过程" }
        return parts.joined(separator: "、")
    }
}

/// Consecutive agent work folded into one disclosure row.
public struct WorkBlock: Identifiable, Hashable, Sendable {
    /// Derived from the first folded row, so it survives live batches and older pages.
    public var id: String
    public var rows: [TimelineRow]
    /// The latest turn is still producing this work.
    public var isLive: Bool
    /// Milliseconds since 1970: when the work started (the prompt, if loaded) and ended.
    public var start: Double
    public var end: Double
    public var summary: WorkSummary
}

public enum TimelineItem: Identifiable, Hashable, Sendable {
    case row(TimelineRow)
    case work(WorkBlock)

    public var id: String {
        switch self {
        case .row(let row): row.id
        case .work(let block): block.id
        }
    }
}

/// Folds each turn the way the official app does: everything the agent did before its
/// final reply collapses into one block under the prompt, and the reply stays visible.
/// Errors and notices (compaction) are never hidden.
public enum TimelineGrouping {
    public static func items(_ rows: [TimelineRow], isLatestTurnOpen: Bool) -> [TimelineItem] {
        var items: [TimelineItem] = []
        items.reserveCapacity(rows.count / 2)
        var turnStart = 0
        var host: TimelineRow?
        for index in rows.indices {
            let row = rows[index]
            if row.kind == .user || (index > 0 && startsNewTurn(after: rows[index - 1], row)) {
                fold(rows[turnStart..<index], host: host, isOpen: false, into: &items)
                if row.kind == .user {
                    items.append(.row(row))
                    host = row
                    turnStart = index + 1
                } else {
                    host = nil
                    turnStart = index
                }
            }
        }
        fold(rows[turnStart...], host: host, isOpen: isLatestTurnOpen, into: &items)
        return items
    }

    private static func startsNewTurn(after previous: TimelineRow, _ row: TimelineRow) -> Bool {
        guard let previousTurn = previous.turnId, let turn = row.turnId else { return false }
        return previousTurn != turn
    }

    private static func isWork(_ row: TimelineRow) -> Bool {
        switch row.kind {
        case .reasoning, .tool, .todo: true
        case .user, .assistant, .error, .notice: false
        }
    }

    /// A closed turn folds everything before its final reply; an open turn folds only
    /// runs of work, so the agent's interim messages stay readable while it runs.
    private static func fold(_ body: ArraySlice<TimelineRow>, host: TimelineRow?, isOpen: Bool, into items: inout [TimelineItem]) {
        guard !body.isEmpty else { return }
        let replyIndex = isOpen ? body.startIndex : (body.lastIndex { $0.kind == .assistant } ?? body.endIndex)
        let firstItem = items.count
        var pending: [TimelineRow] = []
        func flush() {
            defer { pending = [] }
            guard pending.contains(where: isWork) else {
                items.append(contentsOf: pending.map(TimelineItem.row))
                return
            }
            // The first block of a turn counts from the prompt, so its duration covers the wait.
            let start = items.count == firstItem ? (host ?? pending[0]).time : pending[0].time
            items.append(.work(block(pending, start: start)))
        }
        for index in body.indices {
            let row = body[index]
            let folds = index < replyIndex ? (row.kind != .error && row.kind != .notice) : isWork(row)
            if folds {
                pending.append(row)
            } else {
                if !pending.isEmpty { flush() }
                items.append(.row(row))
            }
        }
        if !pending.isEmpty { flush() }
        // Only a block still at the end is in progress; once the reply streams, it is done.
        if isOpen, items.count > firstItem, case .work(var live) = items[items.count - 1] {
            live.isLive = true
            items[items.count - 1] = .work(live)
        }
    }

    private static func block(_ rows: [TimelineRow], start: Double) -> WorkBlock {
        var summary = WorkSummary()
        var edited = Set<String>(), read = Set<String>()
        for row in rows {
            switch row.kind {
            case .reasoning: summary.thoughts += 1
            case .assistant: summary.messages += 1
            case .tool:
                guard let tool = row.tool else { continue }
                if tool.status == "failed" { summary.failedTools += 1 }
                let path = tool.path ?? tool.summary
                switch tool.kind {
                case "edit", "write": edited.insert(path)
                case "read": read.insert(path)
                case "shell": summary.commands += 1
                case "search": summary.searches += 1
                default: summary.otherTools += 1
                }
            default: break
            }
        }
        summary.editedFiles = edited.count
        summary.readFiles = read.count
        return WorkBlock(id: "work-\(rows[0].id)", rows: rows, isLive: false,
                         start: start, end: max(rows[rows.count - 1].time, start), summary: summary)
    }
}
