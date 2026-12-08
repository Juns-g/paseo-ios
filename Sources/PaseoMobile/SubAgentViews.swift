// The parent's sub-agent track and the child's parent pill follow paseo/packages/app/src/subagents/track.tsx
// and panels/agent-tracks.tsx (ParentAgentCallout) (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra).
// Read-only here: opening only, no archive or detach.
import PaseoCore
import SwiftUI

/// Over a parent's composer: "⑂ 子任务 13 · 2 运行中" (or "同工作区 3" for a workspace's lead).
/// Opens the list of what it holds.
struct SubAgentsPill: View {
    let agent: AgentSummary
    @Environment(AppStore.self) private var store
    // Read here, by the presenter, and handed to the sheet.
    @Environment(\.isSplitLayout) private var isSplit
    @State private var showsList = false

    var body: some View {
        let family = store.folded
        if let rollup = family.rollup(of: agent) {
            Button {
                showsList = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                    Text(rollup.title)
                    if rollup.needsInput > 0 {
                        Text("· \(rollup.needsInput) 待处理").foregroundStyle(AgentCue.needsInput.color)
                    } else if rollup.running > 0 {
                        Text("· \(rollup.running) 运行中").foregroundStyle(AgentCue.working.color)
                    }
                    Image(systemName: "chevron.up").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel("\(rollup.title) 个，\(rollup.text)")
            .sheet(isPresented: $showsList) {
                SubAgentsSheet(parent: agent, isSplit: isSplit)
            }
            #if DEBUG
            .task {
                // Read-only screenshots: `-PaseoChildren YES` with `-PaseoOpen agent:<parent id>`.
                if UserDefaults.standard.bool(forKey: "PaseoChildren") {
                    try? await Task.sleep(for: .seconds(1.5))
                    showsList = true
                }
            }
            #endif
        }
    }
}

/// What a row holds (a parent's sub-agents, a workspace's other conversations) in list rows, working
/// or waiting first, then the newest. Tapping one opens it.
private struct SubAgentsSheet: View {
    let parent: AgentSummary
    let isSplit: Bool
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    /// One row of the list, for sizing the iPad card to about ten of them.
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 64

    var body: some View {
        let family = store.folded
        let children = family.children(of: parent)
        let noun = family.rollup(of: parent)?.isWorkspace == true ? "同工作区" : "子任务"
        NavigationStack {
            TimelineView(.everyMinute) { context in
                List(children, id: \.key) { child in
                    Button {
                        guard let ref = child.ref else { return }
                        dismiss()
                        router.push(ref)
                    } label: {
                        AgentRow(agent: child, context: AgentRowContext(now: context.date, showsPin: false, showsProject: false))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(RowMetrics.insets)
                }
                .listStyle(.plain)
                .overlay {
                    if children.isEmpty { ContentUnavailableView("没有子任务", systemImage: "arrow.triangle.branch", description: Text("这个会话还没有派出子任务。")) }
                }
            }
            .navigationTitle("\(noun)（\(children.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(role: .close) { dismiss() } }
            }
        }
        .modifier(SheetSizing(isSplit: isSplit, idealHeight: rowHeight * CGFloat(min(max(children.count, 3), 10)) + 72))
    }
}

/// iPhone: a half-height sheet that can grow. iPad: a centred card, as 设置 and 新建对话 present (height
/// detents would make it a short bottom sheet over the whole window), tall enough for about ten rows.
private struct SheetSizing: ViewModifier {
    let isSplit: Bool
    let idealHeight: CGFloat

    func body(content: Content) -> some View {
        if isSplit {
            content
                .frame(idealHeight: idealHeight)
                .presentationSizing(.form.fitted(horizontal: false, vertical: true))
        } else {
            content
                .presentationDetents([.medium, .large])
        }
    }
}

/// Under a sub-agent's header: "来自：<parent title>". Goes back to the parent (or opens it).
struct ParentAgentPill: View {
    let agent: AgentSummary
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router

    var body: some View {
        if let parent = store.subAgents.parent(of: agent), let ref = parent.ref {
            Button {
                router.back(to: ref)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.turn.left.up")
                    Text("来自：\(parent.displayTitle)")
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .readableColumn()
            .accessibilityLabel("来自 \(parent.displayTitle)，打开上级会话")
        }
    }
}
