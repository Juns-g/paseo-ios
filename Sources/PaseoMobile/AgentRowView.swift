// Adapted from monocode/mobile/src/features/sessions/SessionCard.tsx (MIT, Copyright (c) 2026 Nick).
import PaseoCore
import SwiftUI

/// What a row needs besides the agent, decided once per list.
struct AgentRowContext {
    var now: Date
    /// Pinned, shown outside the pinned section (as under a status or "all" grouping filter).
    var showsPin: Bool
    /// The row sits in a section that does not already name its project.
    var showsProject: Bool
    /// Which host the row is on, when the list shows more than one ("mini", "Laptop").
    var hostBadge: String? = nil
    /// A parent row's sub-agents: how many, and how many work or wait.
    var subAgents: SubAgentFamily.Rollup? = nil
    /// A sub-agent shown as its own row (search, a filter, its parent hidden): its parent's title.
    var parentTitle: String? = nil
}

/// List row metrics in the proportions of Mail and Messages: 10 pt above and below, 3 pt between lines.
enum RowMetrics {
    static let insets = EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
    static let lineSpacing: CGFloat = 3
}

/// The host a row lives on, in a quiet capsule.
struct HostBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.quaternary.opacity(0.7), in: .capsule)
            .fixedSize()
            .accessibilityLabel("主机 \(label)")
    }
}

/// The one thing a row says about its agent's state, in Monocode's colours: the accent while it
/// works or is unread, orange when it waits for the user, red when it failed.
enum AgentCue {
    case needsInput, failed, working, unread, none

    init(_ agent: AgentSummary) {
        if agent.bucket == .needsInput {
            self = .needsInput
        } else if agent.bucket == .failed {
            self = .failed
        } else if agent.isRunning || agent.bucket == .running {
            self = .working
        } else if agent.isUnread {
            self = .unread
        } else {
            self = .none
        }
    }

    var color: Color {
        switch self {
        case .needsInput: .orange
        case .failed: .red
        case .working, .unread: .accentColor
        case .none: .clear
        }
    }

    var label: String? {
        switch self {
        case .needsInput: "需要处理"
        case .failed: "出错"
        case .working: "运行中"
        case .unread: "未读"
        case .none: nil
        }
    }
}

/// Monocode's detailed SessionCard: two lines, the Paseo title with its time, then the branch
/// (and project) — or what the agent waits for — with the model and its provider's mark. A leading
/// emoji is the title's first glyph, as in ChatGPT's and Claude's sidebars, so every row's title,
/// meta line and separator share one leading edge.
struct AgentRow: View {
    let agent: AgentSummary
    let context: AgentRowContext

    var body: some View {
        let cue = AgentCue(agent)
        VStack(alignment: .leading, spacing: RowMetrics.lineSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(TitleText.inlineEmoji(agent.displayTitle))
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                if cue == .unread {
                    Circle().fill(cue.color).frame(width: 7, height: 7)
                }
                if context.showsPin {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("已置顶")
                }
                Spacer(minLength: 6)
                // The right edge holds one thing only: the time, or Monocode's "⠹ 运行中".
                CueTime(cue: cue, date: agent.updatedDate, now: context.now)
            }
            // No label chips: the official sidebar leaves agents' key=value labels out of its rows (they
            // are often other agents' bookkeeping). They stay searchable and are listed in 添加标签.
            AgentRowMeta(agent: agent, cue: cue, showsProject: context.showsProject, hostBadge: context.hostBadge,
                         subAgents: context.subAgents, parentTitle: context.parentTitle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Separators start at the title, as in Messages.
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityElement(children: .combine)
    }
}

/// Monocode's drawer row: one line, the provider's mark where a chat app shows its icon (the
/// terminal spinner takes its place while the agent works), the title, and a compact age.
struct CompactAgentRow: View {
    @Environment(AppStore.self) private var store
    let agent: AgentSummary
    let context: AgentRowContext

    var body: some View {
        let cue = AgentCue(agent)
        HStack(spacing: 12) {
            AgentMark(provider: ModelReference.mark(provider: agent.provider,
                                                   baseProvider: store.session(for: agent)?.providerBases[agent.provider],
                                                   model: agent.model), cue: cue)
            Text(agent.displayTitle)
                .font(.system(size: 17, weight: cue == .unread ? .semibold : .regular))
                .lineLimit(1)
            Spacer(minLength: 6)
            if context.showsPin {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if let badge = context.hostBadge { HostBadge(label: badge) }
            if let rollup = context.subAgents { SubAgentCount(rollup: rollup) }
            Text(RelativeTime.age(of: agent.updatedDate, now: context.now))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
        .frame(minHeight: 32)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .accessibilityElement(children: .combine)
    }
}

/// The row's mark, as wide as a nav row's icon so titles start level. A dot on its corner carries
/// unread, waiting or failed; while the agent works, the spinner stands in for the mark.
private struct AgentMark: View {
    let provider: String
    let cue: AgentCue

    var body: some View {
        ZStack {
            if cue == .working {
                TerminalSpinner()
                    .font(.system(size: 18))
                    .foregroundStyle(cue.color)
            } else {
                ProviderMark(provider: provider, size: 20)
            }
        }
        .frame(width: 22, height: 22)
        .overlay(alignment: .topTrailing) {
            if cue == .needsInput || cue == .failed || cue == .unread {
                Circle()
                    .fill(cue.color)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
                    .offset(x: 3, y: -3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(cue.label ?? "")
        .accessibilityHidden(cue.label == nil)
    }
}

/// The time, or Monocode's "⠹ 运行中" while the agent works. Waiting and failed states are
/// spelled out on the second line in their colour, so the right edge stays a single column.
private struct CueTime: View {
    let cue: AgentCue
    let date: Date
    let now: Date

    var body: some View {
        Group {
            if cue == .working {
                HStack(spacing: 4) {
                    TerminalSpinner()
                    Text("运行中")
                }
                .foregroundStyle(cue.color)
            } else {
                Text(CompactTime.string(for: date, now: now))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .font(.subheadline)
        .lineLimit(1)
        .fixedSize()
        .accessibilityLabel(cue == .working ? "运行中" : CompactTime.string(for: date, now: now))
    }
}

/// Branch (with the project when the section doesn't name it) on the left — or, in its colour,
/// what the agent waits for or why it failed — and the model with its provider's mark on the right.
private struct AgentRowMeta: View {
    @Environment(AppStore.self) private var store
    let agent: AgentSummary
    let cue: AgentCue
    let showsProject: Bool
    let hostBadge: String?
    let subAgents: SubAgentFamily.Rollup?
    let parentTitle: String?
    /// The least a state or "↳ parent" line keeps: one glyph and an ellipsis ("日…"), so it is never cut
    /// mid-glyph without one.
    @ScaledMetric(relativeTo: .subheadline) private var minimumPlace: CGFloat = 32

    var body: some View {
        // Widths are shared out by `RowMetaWidths`, not by layout priority: the place keeps its floor
        // before the model shrinks, and nothing reports a size it wasn't given (which once let the
        // sub-agent count draw over a cut branch).
        RowMetaLayout(minimumPlace: minimumPlace) {
            if let hostBadge { HostBadge(label: hostBadge).rowMetaRole(.fixed) }
            if parentTitle == nil, state == nil, let floor = placeFloor {
                floor.fixedSize().hidden().accessibilityHidden(true).rowMetaRole(.floor)
            }
            Group {
                if let parentTitle {
                    // A sub-agent on its own row says whose it is (its branch is its parent's anyway).
                    let hint = Text(verbatim: "↳ \(parentTitle)")
                    if let state {
                        Text("\(Text(state).foregroundStyle(cue.color)) \(Text(verbatim: "·").foregroundStyle(.tertiary)) \(hint)")
                    } else {
                        hint
                    }
                } else if let state {
                    Text(state)
                        .foregroundStyle(cue.color)
                } else {
                    place
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .rowMetaRole(.place)
            if let subAgents {
                // Short and never truncated: a parent row is where folded work in progress shows.
                SubAgentCount(rollup: subAgents).rowMetaRole(.count)
            }
            if let model = ModelName.display(agent.model) {
                Text(model)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .rowMetaRole(.model)
            }
            // Small and dimmed, so the second line stays lighter than the title.
            ProviderMark(provider: ModelReference.mark(provider: agent.provider,
                                                        baseProvider: store.session(for: agent)?.providerBases[agent.provider],
                                                        model: agent.model), size: 12)
                .opacity(0.55)
                .rowMetaRole(.mark)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private var state: String? {
        switch cue {
        case .needsInput: agent.pendingPermissions.first.map { "等待你处理：\($0.title)" } ?? "等待你处理"
        case .failed: agent.lastError.map { SessionError.classify($0).title } ?? "出错"
        default: nil
        }
    }

    /// The branch icon and the branch's first eight characters (then "…"), the least the place shows.
    private var placeFloor: Text? {
        guard let branch = agent.branch, !branch.isEmpty else { return nil }
        let icon = Text(Image(systemName: "arrow.triangle.branch")).font(.caption)
        let shown = branch.count > 8 ? "\(branch.prefix(8))…" : branch
        return Text("\(icon) \(shown)")
    }

    /// Branch and project, as one text so it truncates once at its end; with neither (a plain
    /// chat), what the conversation is about.
    private var place: Text {
        let branch = agent.branch.flatMap { $0.isEmpty ? nil : $0 }
        let icon = Text(Image(systemName: "arrow.triangle.branch")).font(.caption).foregroundStyle(.tertiary)
        let dot = Text(verbatim: "·").foregroundStyle(.tertiary)
        switch (branch, showsProject) {
        case (let branch?, true): return Text("\(icon) \(branch) \(dot) \(agent.projectName)")
        case (let branch?, false): return Text("\(icon) \(branch)")
        case (nil, true): return Text(verbatim: agent.projectName)
        case (nil, false): return Text(verbatim: agent.preview ?? "")
        }
    }
}

/// A parent row's sub-agents, short: "↳ 9", "↳ 2 运行中", "↳ 1 待处理", in the colour of the most
/// urgent child. Its own symbol (the "↳" of a child's "↳ parent"), not the branch icon beside it.
private struct SubAgentCount: View {
    let rollup: SubAgentFamily.Rollup

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.turn.down.right").font(.caption2.weight(.semibold))
            Text(rollup.compactText).monospacedDigit()
        }
        .foregroundStyle(Self.color(rollup))
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rollup.text)
    }

    static func color(_ rollup: SubAgentFamily.Rollup) -> Color {
        if rollup.needsInput > 0 { return AgentCue.needsInput.color }
        if rollup.running > 0 { return AgentCue.working.color }
        return .secondary
    }
}

// MARK: - Second-line layout

private enum RowMetaRole {
    /// Always its full width: the host badge.
    case fixed
    /// Branch · project (or a state); takes what is left, down to its floor.
    case place
    /// Hidden; its width is the place's floor.
    case floor
    /// The sub-agent count, right after the place.
    case count
    /// The model name, on the right; gives way below the place's floor.
    case model
    /// The provider mark after the model.
    case mark
}

private struct RowMetaRoleKey: LayoutValueKey {
    static let defaultValue = RowMetaRole.fixed
}

private extension View {
    func rowMetaRole(_ role: RowMetaRole) -> some View { layoutValue(key: RowMetaRoleKey.self, value: role) }
}

/// "[badge] ⑂ branch · project [↳ N] … model [mark]" on one baseline: the leading group flush left with
/// 8 pt between parts, the model and its mark flush right, at least 4 pt between the two.
private struct RowMetaLayout: Layout {
    var minimumPlace: CGFloat
    var spacing: CGFloat = 8
    var markSpacing: CGFloat = 5
    var gap: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let placed = frames(width: proposal.width, subviews: subviews)
        let width = proposal.width ?? placed.map(\.frame.maxX).max() ?? 0
        return CGSize(width: width, height: placed.map(\.frame.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, frame) in frames(width: bounds.width, subviews: subviews) {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat?, subviews: Subviews) -> [(index: Int, frame: CGRect)] {
        func first(_ role: RowMetaRole) -> Int? { subviews.indices.first { subviews[$0][RowMetaRoleKey.self] == role } }
        let fixed = subviews.indices.filter { subviews[$0][RowMetaRoleKey.self] == .fixed }
        let place = first(.place), floor = first(.floor), count = first(.count), model = first(.model), mark = first(.mark)
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }

        let leadingFixed = fixed.reduce(0) { $0 + ideal[$1].width + spacing }
        let countWidth = count.map { ideal[$0].width + spacing } ?? 0
        let markWidth = mark.map { ideal[$0].width + (model == nil ? 0 : markSpacing) } ?? 0
        let placeIdeal = place.map { ideal[$0].width } ?? 0
        let modelIdeal = model.map { ideal[$0].width } ?? 0
        let placeFloor = floor.map { ideal[$0].width } ?? minimumPlace
        let available = (width ?? .infinity) - leadingFixed - countWidth - markWidth - gap
        let share = RowMetaWidths.allocate(available: available, place: placeIdeal, placeFloor: placeFloor, model: modelIdeal)

        // Each part at the width it was given (a truncating text may come back narrower, never wider).
        var sizes = ideal
        if let place { sizes[place] = sized(subviews[place], width: share.place) }
        if let model { sizes[model] = sized(subviews[model], width: share.model) }
        if let floor { sizes[floor] = .zero }

        var x: [Int: CGFloat] = [:]
        var cursor: CGFloat = 0
        for index in fixed {
            x[index] = cursor
            cursor += sizes[index].width + spacing
        }
        if let place {
            x[place] = cursor
            if let floor { x[floor] = cursor }
            cursor += sizes[place].width + spacing
        }
        if let count {
            x[count] = cursor
            cursor += sizes[count].width + spacing
        }
        // The model group sits flush right (right after the leading group when there is no width).
        let modelGroup = (model.map { sizes[$0].width } ?? 0) + markWidth
        var trailing = width.map { $0 - modelGroup } ?? (cursor - spacing + gap)
        if let model {
            x[model] = trailing
            trailing += sizes[model].width + markSpacing
        }
        if let mark { x[mark] = trailing }

        // One first-text baseline for every part.
        let baselines = subviews.indices.map { index in
            subviews[index].dimensions(in: ProposedViewSize(sizes[index]))[VerticalAlignment.firstTextBaseline]
        }
        let baseline = baselines.max() ?? 0
        return subviews.indices.map { index in
            (index, CGRect(x: x[index] ?? 0, y: baseline - baselines[index], width: sizes[index].width, height: sizes[index].height))
        }
    }

    private func sized(_ subview: LayoutSubview, width: CGFloat) -> CGSize {
        let size = subview.sizeThatFits(ProposedViewSize(width: max(0, width), height: nil))
        return CGSize(width: min(size.width, max(0, width)), height: size.height)
    }
}
