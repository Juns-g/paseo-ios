// Adapted from monocode-native/crates/mobile-link/src/transcript.rs (Transcript::frame, project,
// markdown_rows, phase) (MIT, Copyright (c) 2026 Nick). Monocode's turns/phases are replaced
// by Paseo's folded timeline (TimelineGrouping, after the official app's turn collapse).
import Foundation

/// What a row does when tapped, and what its live parts show.
public enum TranscriptAction: Hashable, Sendable {
    case none
    case user(User)
    case fold(Fold)
    case step(Step)
    case error(text: String)
    case footer(Footer)
    case live(Live)

    public struct User: Hashable, Sendable {
        public var at: Double
        public var expanded: Bool
    }

    /// A turn's folded work: "Opus 5.5 · 用时 1分33秒", or the live line while it runs.
    public struct Fold: Hashable, Sendable {
        public var id: String
        public var open: Bool
        public var expandable: Bool
        public var live: Bool
        public var failed: Bool
        public var label: String
        /// Live only: "12 个工具"; the elapsed time since `since` follows it.
        public var detail: String?
        public var since: Double?
        /// The turn ended before the agent replied (stopped by the user, usually).
        public var stopped = false
    }

    public struct Step: Hashable, Sendable {
        public var id: String
        public var open: Bool
        public var expandable: Bool
        /// SF Symbol name.
        public var icon: String
        public var status: String?
    }

    public struct Footer: Hashable, Sendable {
        public var copyText: String
        public var model: String?
        public var duration: Double?
        public var completedAt: Double
        public var summary: WorkSummary?
    }

    /// The running turn's line when no live work block shows it.
    public struct Live: Hashable, Sendable {
        public var label: String
        public var since: Double?
    }

    /// Whether a toggleable row is open now (a fold, a step, a long prompt).
    public var isOpen: Bool? {
        switch self {
        case .fold(let fold): fold.open
        case .step(let step): step.open
        case .user(let user): user.expanded
        default: nil
        }
    }

    public var toggleID: String? {
        switch self {
        case .fold(let fold) where fold.expandable: fold.id
        case .step(let step) where step.expandable: step.id
        default: nil
        }
    }
}

/// The transcript as the native view needs it, rebuilt from the folded timeline.
public struct TranscriptInput: Sendable, Equatable {
    public var items: [TimelineItem]
    public var isRunning: Bool
    /// Work blocks start open when true; `flipped` holds folds, steps and long prompts the user toggled.
    public var openByDefault: Bool
    public var flipped: Set<String>
    /// Display name of the agent's model ("Opus 5.5").
    public var model: String?
    /// Pending approval or question, shown as the live line.
    public var waiting: Waiting?
    public var error: String?
    /// Milliseconds since 1970. The latest turn counts as stopped (ended with no reply) only once its
    /// prompt is `stopSettleMs` old, so a just-sent prompt never flashes "已停止" before the agent starts.
    /// Nil treats it as settled.
    public var now: Double?
    /// The agent itself reports the latest turn failed (its error may not be in the timeline),
    /// so a missing reply there is a failure, not a stop.
    public var latestTurnFailed = false
    /// How far each Markdown image has loaded, by its source as written; absent means loading.
    public var images: [String: TranscriptImageState] = [:]

    public enum Waiting: Sendable, Equatable {
        case approval(String)
        case question(String)
    }

    public init(items: [TimelineItem], isRunning: Bool, openByDefault: Bool = false, flipped: Set<String> = [],
                model: String? = nil, waiting: Waiting? = nil, error: String? = nil, now: Double? = nil,
                latestTurnFailed: Bool = false) {
        self.items = items
        self.isRunning = isRunning
        self.openByDefault = openByDefault
        self.flipped = flipped
        self.model = model
        self.waiting = waiting
        self.error = error
        self.now = now
        self.latestTurnFailed = latestTurnFailed
    }
}

/// Owns the incremental Markdown of every message; not thread-safe, keep it on one queue.
public final class TranscriptProjector {
    private var markdown: [String: TranscriptMarkdown] = [:]
    private var used: Set<String> = []

    public init() {}

    public static let liveID = "transcript-live"
    /// How long a just-sent prompt may wait for the agent to start before its turn reads as stopped.
    public static let stopSettleMs: Double = 5000

    public func rows(for input: TranscriptInput) -> [TranscriptRow] {
        used.removeAll(keepingCapacity: true)
        var rows: [TranscriptRow] = []
        rows.reserveCapacity(input.items.count * 4)
        if let error = input.error {
            var row = TranscriptRow(id: "transcript-error", kind: .notice, text: error)
            row.presentation.top = 8
            rows.append(row)
        }
        let items = input.items
        // Turn boundaries: each user prompt starts one; the last turn may still be running.
        var turnStart = 0
        for index in items.indices {
            if case .row(let row) = items[index], row.kind == .user, index > 0 {
                project(turn: items[turnStart..<index], open: false, latest: false, input: input, into: &rows)
                turnStart = index
            }
        }
        project(turn: items[turnStart...], open: input.isRunning, latest: true, input: input, into: &rows)
        if input.isRunning, let live = waitingLine(input) { rows.append(live) }
        markdown = markdown.filter { used.contains($0.key) }
        for index in rows.indices where rows[index].image != nil {
            rows[index].image!.state = input.images[rows[index].image!.source] ?? .loading
        }
        return rows
    }

    private func isOpen(_ id: String, default value: Bool, _ input: TranscriptInput) -> Bool {
        input.flipped.contains(id) != value
    }

    private func project(turn: ArraySlice<TimelineItem>, open: Bool, latest: Bool, input: TranscriptInput, into rows: inout [TranscriptRow]) {
        guard !turn.isEmpty else { return }
        var prompt: TimelineRow?
        var lastTime: Double = 0
        var reply: TimelineRow?
        var block: WorkBlock?
        for item in turn {
            switch item {
            case .row(let row):
                lastTime = max(lastTime, row.time)
                if row.kind == .user, prompt == nil { prompt = row }
                if row.kind == .assistant { reply = row }
            case .work(let work):
                lastTime = max(lastTime, work.end)
                if block == nil { block = work }
            }
        }
        // The daemon keeps no marker for a canceled turn (the official app only closes its stream),
        // so a finished turn that never replied and didn't fail reads as stopped.
        let failed = (latest && input.latestTurnFailed) || turn.contains { if case .row(let row) = $0 { row.kind == .error } else { false } }
        let settled = !latest || prompt.map { input.now == nil || input.now! - $0.time > Self.stopSettleMs } ?? true
        let stopped = !open && prompt != nil && reply == nil && !failed && settled
        let duration = prompt.map { max(0, (lastTime - $0.time) / 1000) }
        let headline = [input.model, duration.flatMap { $0 >= 1 ? "用时 \(CompactTime.duration($0))" : nil }]
            .compactMap { $0 }.joined(separator: " · ")
        var previous: TimelineItem?
        var headed = false
        for item in turn {
            switch item {
            case .row(let row):
                if row.kind != .user, !open, !headed, prompt != nil, !headline.isEmpty {
                    // A closed turn without folded work still says who answered and how long it took.
                    var head = TranscriptRow(id: "\(prompt!.id):head", kind: .fold, text: headline)
                    head.action = .fold(.init(id: head.id, open: false, expandable: false, live: false,
                                              failed: false, label: headline))
                    rows.append(head)
                }
                if row.kind != .user { headed = true }
                message(row, after: previous, input: input, into: &rows)
            case .work(let work):
                headed = true
                var label = open || work.id != block?.id ? work.summary.label : (headline.isEmpty ? work.summary.label : headline)
                if stopped, work.id == block?.id { label = "已停止 · " + work.summary.label }
                fold(work, label: label, stopped: stopped && work.id == block?.id, input: input, into: &rows)
            }
            previous = item
        }
        if stopped, block == nil, let prompt {
            var row = TranscriptRow(id: "\(prompt.id):stopped", kind: .fold, text: "已停止")
            row.action = .fold(.init(id: row.id, open: false, expandable: false, live: false, failed: false,
                                     label: "已停止", stopped: true))
            row.source = prompt.id
            rows.append(row)
        }
        if !open, let prompt, let reply {
            var footer = TranscriptRow(id: "\(prompt.id):footer", kind: .footer)
            footer.source = reply.id
            footer.action = .footer(.init(copyText: reply.text, model: input.model, duration: duration,
                                          completedAt: lastTime, summary: block?.summary))
            rows.append(footer)
        }
    }

    private func message(_ row: TimelineRow, after previous: TimelineItem?, input: TranscriptInput, into rows: inout [TranscriptRow]) {
        switch row.kind {
        case .user:
            var user = TranscriptRow(id: row.id, kind: .user, text: row.text)
            user.action = .user(.init(at: row.time, expanded: input.flipped.contains(row.id)))
            user.source = row.id
            rows.append(user)
        case .assistant:
            let from = rows.count
            markdownRows(id: row.id, text: row.text, source: row.id, into: &rows)
            if rows.count > from {
                let underLine: Bool = if case .work = previous { true } else { false }
                rows[from].presentation.top = underLine ? 4 : 12
                rows[rows.count - 1].presentation.bottom = 4
            }
        case .error:
            var error = TranscriptRow(id: row.id, kind: .error, text: row.text)
            error.action = .error(text: row.text)
            error.source = row.id
            rows.append(error)
        case .notice:
            var notice = TranscriptRow(id: row.id, kind: .notice, text: row.text)
            notice.source = row.id
            rows.append(notice)
        case .reasoning, .tool, .todo:
            // Work outside a block (rare): one step each.
            step(row, id: row.id, input: input, into: &rows)
        }
    }

    private func fold(_ work: WorkBlock, label: String, stopped: Bool = false, input: TranscriptInput, into rows: inout [TranscriptRow]) {
        let open = isOpen(work.id, default: input.openByDefault, input)
        let failed = work.summary.failedTools > 0
        var row = TranscriptRow(id: work.id, kind: .fold, text: label)
        if work.isLive {
            let tools = work.rows.count { $0.kind == .tool }
            let text = switch input.waiting {
            case .approval: "等待你的批准"
            case .question: "等待你的回答"
            case nil: Self.describe(work.rows.last)
            }
            row.runs = [TranscriptRun(text: text)]
            row.action = .fold(.init(id: work.id, open: open, expandable: true, live: true, failed: failed,
                                     label: text, detail: tools > 0 ? "\(tools) 个工具" : nil, since: work.start))
        } else {
            row.action = .fold(.init(id: work.id, open: open, expandable: true, live: false, failed: failed, label: label,
                                     stopped: stopped))
        }
        rows.append(row)
        guard open else { return }
        let from = rows.count
        for (index, entry) in work.rows.enumerated() {
            let start = rows.count
            let id = "\(work.id)/\(entry.id)"
            if entry.kind == .assistant {
                markdownRows(id: id, text: entry.text, source: entry.id, into: &rows)
                if rows.count > start {
                    rows[start].presentation.top = 4
                    rows[rows.count - 1].presentation.bottom = 4
                    for i in start..<rows.count { rows[i].presentation.muted = true }
                }
            } else {
                step(entry, id: id, input: input, into: &rows)
            }
            for i in start..<rows.count {
                rows[i].presentation.foldRail = true
                rows[i].presentation.foldBranch = i == start
                rows[i].presentation.foldTail = index + 1 == work.rows.count
            }
            if rows.count > start, index + 1 == work.rows.count { rows[rows.count - 1].presentation.bottom += 6 }
        }
        if rows.count > from { rows[from].presentation.top += 2 }
    }

    /// One tool call, thought or task list; opens to its detail.
    private func step(_ row: TimelineRow, id: String, input: TranscriptInput, into rows: inout [TranscriptRow]) {
        let detail = Self.detail(row)
        let open = !detail.isEmpty && isOpen(id, default: false, input)
        var line = TranscriptRow(id: id, kind: row.tool?.status == "failed" ? .errorStep : .step)
        let (title, summary) = Self.label(row)
        line.runs = [TranscriptRun(text: title, bold: true)]
        if !summary.isEmpty { line.runs.append(TranscriptRun(text: " " + summary)) }
        line.action = .step(.init(id: id, open: open, expandable: !detail.isEmpty, icon: Self.icon(row), status: row.tool?.status))
        line.source = row.id
        rows.append(line)
        guard open else { return }
        if row.kind == .tool {
            // Command output and diffs, one row per line in a horizontally scrolling block.
            let lines = detail.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n")
            let shown = lines.prefix(400)
            let group = "\(id)/detail"
            for (index, text) in shown.enumerated() {
                var code = TranscriptRow(id: "\(group):\(index)", kind: .code, text: text)
                code.presentation.group = group
                code.source = row.id
                code.presentation.first = index == 0
                code.presentation.last = index + 1 == shown.count
                code.presentation.listDepth = 1
                code.presentation.top = index == 0 ? 4 : 0
                code.presentation.bottom = index + 1 == shown.count ? 6 : 0
                rows.append(code)
            }
            if lines.count > shown.count {
                var more = TranscriptRow(id: "\(group):more", kind: .notice, text: "还有 \(lines.count - shown.count) 行未显示")
                more.presentation.listDepth = 1
                rows.append(more)
            }
        } else {
            let start = rows.count
            markdownRows(id: "\(id)/text", text: detail, source: row.id, into: &rows)
            for i in start..<rows.count {
                rows[i].presentation.muted = true
                rows[i].presentation.listDepth += 1
            }
            if rows.count > start { rows[rows.count - 1].presentation.bottom += 4 }
        }
    }

    private func waitingLine(_ input: TranscriptInput) -> TranscriptRow? {
        let last = input.items.last
        if case .work(let block) = last, block.isLive { return nil }
        var since: Double?
        let label: String
        switch input.waiting {
        case .approval: label = "等待你的批准"
        case .question: label = "等待你的回答"
        case nil:
            if case .row(let row) = last, row.kind == .assistant {
                label = "正在回复…"
            } else {
                label = "正在思考…"
                since = input.items.last { if case .row(let row) = $0 { row.kind == .user } else { false } }
                    .flatMap { if case .row(let row) = $0 { row.time } else { nil } }
            }
        }
        var row = TranscriptRow(id: Self.liveID, kind: .live, text: label)
        row.action = .live(.init(label: label, since: since))
        return row
    }

    private func markdownRows(id: String, text: String, source: String, into rows: inout [TranscriptRow]) {
        used.insert(id)
        markdown[id, default: TranscriptMarkdown()].update(id: id, text: text)
        let from = rows.count
        rows.append(contentsOf: markdown[id]!.rows)
        for index in from..<rows.count { rows[index].source = source }
    }

    // MARK: Labels

    /// "正在运行 git status", from the latest step of the live turn.
    public static func describe(_ row: TimelineRow?) -> String {
        guard let row else { return "正在思考…" }
        switch row.kind {
        case .tool:
            guard let tool = row.tool, tool.status == "running" else { return "正在思考…" }
            let target = tool.summary.isEmpty ? "" : " \(tool.summary)"
            return "正在\(toolTitle(tool))\(target)"
        case .todo: return "正在更新任务…"
        case .assistant: return "正在回复…"
        default: return "正在思考…"
        }
    }

    public static func toolTitle(_ tool: ToolInfo) -> String {
        switch tool.kind {
        case "shell": "运行"
        case "read": "读取"
        case "edit": "编辑"
        case "write": "写入"
        case "search": "搜索"
        case "fetch": "获取"
        case "sub_agent": "子智能体"
        case "plan": "计划"
        default: tool.name
        }
    }

    static func label(_ row: TimelineRow) -> (String, String) {
        switch row.kind {
        case .reasoning: return ("思考", firstLine(row.text))
        case .todo: return ("任务", firstLine(row.text))
        default:
            guard let tool = row.tool else { return ("工具", "") }
            return (toolTitle(tool), firstLine(tool.summary))
        }
    }

    static func detail(_ row: TimelineRow) -> String {
        switch row.kind {
        case .reasoning, .todo: return row.text.contains("\n") || row.text.count > 60 ? row.text : ""
        default:
            guard let tool = row.tool else { return "" }
            let long = tool.summary.count > 60 || tool.summary.contains("\n") ? tool.summary : ""
            return [long, tool.detail].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }

    static func icon(_ row: TimelineRow) -> String {
        switch row.kind {
        case .reasoning: return "brain"
        case .todo: return "checklist"
        default:
            guard let tool = row.tool else { return "wrench.and.screwdriver" }
            switch tool.status {
            case "failed": return "xmark.circle"
            case "canceled": return "slash.circle"
            default: break
            }
            switch tool.kind {
            case "shell": return "terminal"
            case "read": return "doc.text"
            case "edit", "write": return "pencil"
            case "search": return "magnifyingglass"
            case "fetch": return "globe"
            case "sub_agent": return "person.2"
            case "plan": return "list.bullet.clipboard"
            default: return "wrench.and.screwdriver"
            }
        }
    }

    private static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }
}

/// Parsing for presentation only. The id remains the exact key used by the catalog and RPCs.
public struct ModelReference: Equatable, Sendable {
    public let id: String
    public let model: String
    public let route: String?

    public init(_ id: String) {
        self.id = id
        if let slash = id.firstIndex(of: "/"),
           let colon = id[..<slash].lastIndex(of: ":"), colon != id.startIndex,
           id.index(after: colon) < slash, id.index(after: slash) < id.endIndex {
            route = String(id[id.index(after: colon)..<slash])
            model = String(id[id.index(after: slash)...])
        } else {
            route = nil
            model = id
        }
    }

    public static func matches(_ query: String, id: String, label: String, aliases: [String] = []) -> Bool {
        query.isEmpty || ([id, label] + aliases).contains { $0.localizedStandardContains(query) }
    }

    private static let providerNames = [
        "claude": "Claude", "codex": "Codex", "cursor": "Cursor", "grok": "Grok", "opencode": "OpenCode",
        "pi": "Pi", "omp": "OMP", "fx": "FX", "hermes": "Hermes", "antigravity": "Antigravity", "devin": "Devin",
        "gemini": "Gemini", "deepseek": "DeepSeek", "trae": "TRAE", "copilot": "Copilot", "kiro": "Kiro", "minimax": "MiniMax",
    ]

    package static func providerDisplayName(_ provider: String) -> String {
        providerNames[mark(provider: provider).lowercased()] ?? (provider.prefix(1).uppercased() + provider.dropFirst())
    }

    public static func mark(provider: String, baseProvider: String? = nil, model: String? = nil, aliases: [String] = []) -> String {
        func family(_ id: String) -> String? {
            let id = id.lowercased()
            return switch id {
            case "agy": "antigravity"
            case "trae", "traecli", "traex": "trae"
            case "dsh", "deepseek": "deepseek"
            case let name where name.hasPrefix("agy-"): "antigravity"
            case let name where name.hasPrefix("omp-"): "omp"
            case let name where name.hasPrefix("codex-"): "codex"
            case let name where name.hasPrefix("claude-"): "claude"
            case let name where name.hasPrefix("trae-"): "trae"
            case let name where name.hasPrefix("deepseek"): "deepseek"
            case "claude", "claude_code", "anthropic": "claude"
            case "codex", "openai", "openai-codex": "codex"
            case "gemini", "google": "gemini"
            case "open-code", "opencode": "opencode"
            case "cursor-agent", "cursor": "cursor"
            case "antigravity", "copilot", "devin", "fx", "grok", "hermes", "kiro", "minimax", "omp", "pi": id
            default: nil
            }
        }
        if let baseProvider, let mark = family(baseProvider) { return mark }
        if let mark = family(provider) { return mark }
        for candidate in [model].compactMap({ $0 }) + aliases {
            let name = ModelReference(candidate).model.lowercased()
            let tail = name.split(whereSeparator: { $0 == "/" || $0 == ":" }).last ?? ""
            if tail.hasPrefix("claude-") { return "claude" }
            if tail.hasPrefix("gpt-") || tail.hasPrefix("codex-") { return "codex" }
            if tail.hasPrefix("gemini-") { return "gemini" }
            if tail.hasPrefix("deepseek") { return "deepseek" }
            if tail.hasPrefix("grok-") { return "grok" }
            if tail.hasPrefix("minimax-") || tail.hasPrefix("minimax_") { return "minimax" }
        }
        return provider
    }
}

/// Short model names for the turn line: "claude-opus-5-5" → "Opus 5.5", "gpt-6.1-sol" → "GPT-6.1 Sol".
public enum ModelName {
    public static func display(_ id: String?) -> String? {
        guard var name = id?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        name = ModelReference(name).model
        // A namespaced model is itself an identifier and keeps its slash components.
        if name.contains("/") { return name }
        if let cut = name.lastIndex(of: ":") { name = String(name[name.index(after: cut)...]) }
        var tokens = name.split(separator: "-").map(String.init)
        guard !tokens.isEmpty else { return nil }
        var prefix = ""
        if tokens[0].lowercased() == "claude", tokens.count > 1 { tokens.removeFirst() }
        if tokens[0].lowercased() == "gpt", tokens.count > 1 {
            prefix = "GPT-" + tokens[1]
            tokens.removeFirst(2)
        }
        // Drop date stamps ("20251101") and join split versions ("5", "5" → "5.5").
        tokens.removeAll { $0.count == 8 && $0.allSatisfy(\.isNumber) }
        var words: [String] = prefix.isEmpty ? [] : [prefix]
        for token in tokens {
            if token.allSatisfy(\.isNumber), let last = words.last, last.allSatisfy({ $0.isNumber || $0 == "." }) {
                words[words.count - 1] = last + "." + token
            } else if token.first?.isNumber == true {
                words.append(token)
            } else {
                words.append(token.prefix(1).uppercased() + token.dropFirst())
            }
        }
        return words.joined(separator: " ")
    }
}
