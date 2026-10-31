import PaseoCore
import SwiftUI

/// One visible row of a conversation: a message, or a folded run of agent work.
struct TimelineItemView: View, Equatable {
    let item: TimelineItem
    let isExpanded: Bool
    let toggle: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.isExpanded == rhs.isExpanded
    }

    var body: some View {
        switch item {
        case .row(let row): MessageRow(row: row)
        case .work(let block): WorkBlockView(block: block, isExpanded: isExpanded, toggle: toggle)
        }
    }
}

struct MessageRow: View {
    let row: TimelineRow
    @Environment(\.conversationFontSize) private var fontSize

    var body: some View {
        switch row.kind {
        case .user:
            UserBubble(text: row.text)
        case .assistant:
            MarkdownText(text: row.text)
        case .reasoning, .tool, .todo:
            WorkLine(row: row)
        case .error:
            Label(row.text, systemImage: "exclamationmark.octagon.fill")
                .font(.subheadline)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        case .notice:
            HStack(spacing: 8) {
                VStack { Divider() }
                Text(row.text).font(.caption).foregroundStyle(.secondary).fixedSize()
                VStack { Divider() }
            }
        }
    }
}

/// The user's message, right-aligned in an accent bubble; very long prompts start folded.
private struct UserBubble: View {
    let text: String
    @Environment(\.conversationFontSize) private var fontSize
    @State private var showsAll = false

    var body: some View {
        let isLong = text.count > 400 || text.utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 } > 10
        VStack(alignment: .trailing, spacing: 4) {
            Text(text)
                .font(.system(size: fontSize))
                .foregroundStyle(.white)
                .lineLimit(isLong && !showsAll ? 8 : nil)
                .textSelection(.enabled)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color.accentColor, in: .rect(cornerRadius: 20))
            if isLong {
                Button(showsAll ? "收起" : "展开全文") { showsAll.toggle() }
                    .font(.footnote)
                    .padding(.trailing, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
        .padding(.top, 8)
    }
}

// MARK: - Work blocks

/// "编辑了 2 个文件、运行了 3 个命令 · 38秒" — expands to one line per step.
struct WorkBlockView: View {
    let block: WorkBlock
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    if block.isLive {
                        LiveActivity(activity: LiveActivity.describe(block.rows.last),
                                     detail: toolCount, since: block.start)
                    } else {
                        Image(systemName: block.summary.failedTools > 0 ? "exclamationmark.circle" : "checklist")
                            .foregroundStyle(block.summary.failedTools > 0 ? .orange : .secondary)
                        Text(summaryText)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(block.rows) { row in
                        if row.kind == .assistant {
                            MarkdownText(text: row.text, scale: 0.9)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            WorkLine(row: row)
                        }
                    }
                }
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(width: 2)
                }
                .padding(.leading, 6)
                .padding(.bottom, 6)
            }
        }
        .animation(.snappy(duration: 0.2), value: isExpanded)
    }

    /// Duration first so it survives truncation: "4分12秒 · 编辑 7 个文件、运行 22 条命令".
    private var summaryText: String {
        let seconds = (block.end - block.start) / 1000
        var parts = seconds >= 1 ? [CompactTime.duration(seconds)] : []
        parts.append(block.summary.label)
        if block.summary.failedTools > 0 { parts.append("\(block.summary.failedTools) 个失败") }
        return parts.joined(separator: " · ")
    }
}

/// The running turn's single line: what the agent is doing now (shimmering, like the
/// thinking line of AI chat apps), an optional detail, and the time since `since`.
struct LiveActivity: View {
    let activity: String
    var detail: String?
    /// Milliseconds since 1970; nil hides the timer.
    var since: Double?

    var body: some View {
        HStack(spacing: 8) {
            PulsingDot()
            ShimmerText(text: activity)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            if since != nil || detail != nil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(trailing(at: context.date))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
        }
        .frame(minHeight: 22)
    }

    private func trailing(at date: Date) -> String {
        let elapsed = since.map { CompactTime.duration(date.timeIntervalSince1970 - $0 / 1000) }
        return [detail, elapsed].compactMap { $0 }.joined(separator: " · ")
    }

    /// "正在运行 git status", from the latest step of the live turn.
    static func describe(_ row: TimelineRow?) -> String {
        guard let row else { return "正在思考…" }
        switch row.kind {
        case .tool:
            guard let tool = row.tool, tool.status == "running" else { return "正在思考…" }
            let target = tool.summary.isEmpty ? "" : " \(tool.summary)"
            return "正在\(WorkLine.title(for: tool))\(target)"
        case .todo: return "正在更新任务…"
        case .assistant: return "正在回复…"
        default: return "正在思考…"
        }
    }
}

extension WorkBlockView {
    fileprivate var toolCount: String? {
        let tools = block.rows.count { $0.kind == .tool }
        return tools > 0 ? "\(tools) 个工具" : nil
    }
}

/// Text with a soft highlight sweeping across it.
struct ShimmerText: View {
    let text: String
    @State private var phase: CGFloat = 0

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .overlay {
                GeometryReader { proxy in
                    LinearGradient(colors: [.clear, .primary.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: proxy.size.width * 0.45)
                        .offset(x: (phase * 1.45 - 0.45) * proxy.size.width)
                }
                .mask(Text(text))
                .allowsHitTesting(false)
            }
            .onAppear {
                withAnimation(.linear(duration: 1.8).repeatForever(autoreverses: false)) { phase = 1 }
            }
            .accessibilityLabel(text)
    }
}

/// A small accent dot breathing while the agent works.
struct PulsingDot: View {
    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 8))
            .foregroundStyle(Color.accentColor)
            .symbolEffect(.pulse, options: .repeat(.continuous))
            .frame(width: 18)
            .accessibilityHidden(true)
    }
}

/// Placeholder bubbles while a conversation without cached history loads.
struct SkeletonThread: View {
    @State private var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(0..<2, id: \.self) { _ in
                bar(width: 220, height: 40, corner: 20).frame(maxWidth: .infinity, alignment: .trailing)
                bar(width: 200, height: 14, corner: 7)
                VStack(alignment: .leading, spacing: 8) {
                    bar(width: nil, height: 14, corner: 7)
                    bar(width: nil, height: 14, corner: 7)
                    bar(width: 180, height: 14, corner: 7)
                }
                .padding(.bottom, 12)
            }
        }
        .opacity(dim ? 0.45 : 1)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever()) { dim = true }
        }
        .accessibilityLabel("正在加载会话")
    }

    private func bar(width: CGFloat?, height: CGFloat, corner: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(.fill.tertiary)
            .frame(maxWidth: width ?? .infinity)
            .frame(width: width, height: height)
    }
}

/// One step inside a work block: reasoning, a tool call or a task list. Tap for details.
struct WorkLine: View {
    let row: TimelineRow
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .foregroundStyle(tint)
                        .frame(width: 18)
                    Text(title).foregroundStyle(.primary)
                    Text(summary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if hasDetail {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    }
                }
                .font(.footnote)
                .padding(.vertical, 5)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!hasDetail)

            if isExpanded {
                switch row.kind {
                case .reasoning, .todo:
                    Text(row.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.leading, 26)
                default:
                    if let tool = row.tool {
                        if tool.summary.count > 60 {
                            CodeBlock(code: tool.summary)
                        }
                        if !tool.detail.isEmpty {
                            CodeBlock(code: tool.detail)
                        }
                    }
                }
            }
        }
    }

    private var hasDetail: Bool {
        switch row.kind {
        case .reasoning, .todo: !row.text.isEmpty
        default: row.tool.map { !$0.detail.isEmpty || $0.summary.count > 60 } ?? false
        }
    }

    private var title: String {
        switch row.kind {
        case .reasoning: "思考"
        case .todo: "任务"
        default: row.tool.map(Self.title(for:)) ?? "工具"
        }
    }

    private var summary: String {
        switch row.kind {
        case .reasoning, .todo:
            row.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        default:
            row.tool?.summary ?? ""
        }
    }

    private var icon: String {
        switch row.kind {
        case .reasoning: return "brain"
        case .todo: return "checklist"
        default:
            guard let tool = row.tool else { return "wrench.and.screwdriver" }
            switch tool.status {
            case "running": return "circle.dotted"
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

    private var tint: Color {
        switch row.tool?.status {
        case "running": .blue
        case "failed": .red
        default: .secondary
        }
    }

    static func title(for tool: ToolInfo) -> String {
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
}

struct CodeBlock: View {
    let code: String

    var body: some View {
        ScrollView(.horizontal) {
            Text(code)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 10))
    }
}
