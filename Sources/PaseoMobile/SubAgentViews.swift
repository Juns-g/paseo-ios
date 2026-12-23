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
        let rollup = family.rollup(of: agent)
        let native = store.session(for: agent)?.providerChildren[agent.id]
        let nativeCount = native?.children.count ?? 0
        if rollup != nil || nativeCount > 0 || native?.error != nil || native?.loading == true {
            let count = (rollup?.count ?? 0) + nativeCount
            let title = nativeCount == 0 ? (rollup?.title ?? "子任务") : "子任务 \(count)"
            let running = (rollup?.running ?? 0) + (native?.children.filter { $0.status == "running" }.count ?? 0)
            let waiting = rollup?.needsInput ?? 0
            Button {
                showsList = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                    Text(title)
                    if waiting > 0 {
                        Text("· \(waiting) 待处理").foregroundStyle(AgentCue.needsInput.color)
                    } else if running > 0 {
                        Text("· \(running) 运行中").foregroundStyle(AgentCue.working.color)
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
            .accessibilityLabel(title)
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
        let badges = store.hostBadges
        let session = store.session(for: parent)
        let bases = session?.providerBases ?? [:]
        let native = session?.providerChildren[parent.id]
        let providerChildren = native?.children.sorted { $0.updatedAt > $1.updatedAt } ?? []
        let count = children.count + providerChildren.count
        let noun = providerChildren.isEmpty && family.rollup(of: parent)?.isWorkspace == true ? "同工作区" : "子任务"
        NavigationStack {
            TimelineView(.everyMinute) { context in
                List {
                    ForEach(children, id: \.key) { child in
                        Button {
                            guard let ref = child.ref else { return }
                            dismiss()
                            router.push(ref)
                        } label: {
                            let base = store.session(for: child)?.providerBases[child.provider]
                            let mark = ModelReference.mark(provider: child.provider, baseProvider: base, model: child.model)
                            let badge = child.hostID != parent.hostID ? child.hostID.flatMap { badges[$0] } : nil
                            AgentRow(agent: child, context: AgentRowContext(now: context.date, providerMark: mark,
                                                                            showsPin: false, showsProject: false,
                                                                            hostBadge: badge, memberHint: family.memberHint(of: child),
                                                                            title: family.title(of: child)))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(RowMetrics.insets)
                    }
                    if let ref = parent.ref, !providerChildren.isEmpty {
                        Section("提供方子任务") {
                            ForEach(providerChildren) { child in
                                NavigationLink {
                                    ProviderChildTimeline(ref: ProviderChildRef(parent: ref, childId: child.id), child: child)
                                } label: {
                                    HStack(spacing: 12) {
                                        ProviderMark(provider: ModelReference.mark(provider: child.provider,
                                                                                  baseProvider: bases[child.provider]),
                                                     size: 20)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(child.name)
                                            if let task = child.description, !task.isEmpty, task != child.name {
                                                Text(task).font(.subheadline).foregroundStyle(.secondary)
                                            }
                                            Text(child.statusLabel).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if native?.loading == true { ProgressView("正在加载提供方子任务…") }
                    if let error = native?.error {
                        VStack(alignment: .leading) {
                            Text(error).font(.footnote)
                            Button("重试") { Task { try? await session?.refreshProviderChildren(parent.id) } }
                        }
                    }
                }
                .listStyle(.plain)
                .overlay {
                    if count == 0, native?.loading != true, native?.error == nil {
                        ContentUnavailableView("没有子任务", systemImage: "arrow.triangle.branch")
                    }
                }
            }
            .navigationTitle("\(noun)（\(count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(role: .close) { dismiss() } }
            }
        }
        .modifier(SheetSizing(isSplit: isSplit, idealHeight: rowHeight * CGFloat(min(max(count, 3), 10)) + 72))
    }
}

private struct ProviderChildTimeline: View {
    let ref: ProviderChildRef
    let child: ProviderChild
    @Environment(AppStore.self) private var store
    @State private var buffer = TimelineBuffer()
    @State private var start: String?
    @State private var end: String?
    @State private var loaded = false
    @State private var refreshing = false
    @State private var refreshAgain = false
    @State private var loadingOlder = false
    @State private var error: String?

    private var session: HostSession? { store.sessions[ref.parent.hostID] }

    var body: some View {
        let descriptor = session?.providerChildren[ref.parent.agentId]?.children.first { $0.id == ref.childId } ?? child
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if buffer.hasOlder, start != nil {
                    Button("加载更早记录") { Task { await loadOlder() } }
                        .disabled(loadingOlder || session?.connection != .connected)
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                    Button("重试") { Task { await refresh() } }.disabled(refreshing)
                } else if !loaded {
                    ProgressView("正在加载子任务记录…")
                } else if buffer.rows.isEmpty {
                    ContentUnavailableView("子任务暂无记录", systemImage: "text.bubble")
                }
                ForEach(buffer.rows) { row in
                    MessageRow(row: row)
                }
            }
            .padding(16)
            .readableColumn()
        }
        .navigationTitle(descriptor.name)
        .navigationBarTitleDisplayMode(.inline)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .task { await refresh() }
        .onChange(of: session?.providerChildRevision(ref)) { _, _ in Task { await refresh() } }
        .onChange(of: session?.connection == .connected) { _, online in
            if online { Task { await refresh() } }
        }
    }

    private func loadOlder() async {
        guard let session, let start, !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        do {
            let page = try await session.providerChildTimeline(ref, before: start)
            guard self.start == start else { return }
            if page.reset || page.epoch != buffer.epoch {
                end = nil
                await refresh()
                return
            }
            self.start = page.start
            buffer.prepend(page.rows, hasOlder: page.hasOlder)
            error = nil
        } catch {
            self.error = failureText(error)
        }
    }

    /// Event bursts share one reader. On a reset or a gap, the host's new tail replaces the old epoch.
    private func refresh() async {
        guard let session else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            do {
                let cursor = end
                var page = try await session.providerChildTimeline(ref, after: cursor)
                if cursor != nil, page.reset || page.epoch != buffer.epoch {
                    page = try await session.providerChildTimeline(ref)
                    replace(with: page)
                } else if cursor == nil {
                    replace(with: page)
                } else {
                    buffer.upsert(page.rows, epoch: page.epoch)
                    end = page.end ?? cursor
                    if page.hasNewer, let end, end != cursor { refreshAgain = true }
                }
                loaded = true
                error = nil
            } catch {
                if !Task.isCancelled { self.error = failureText(error) }
                return
            }
        } while refreshAgain && !Task.isCancelled
    }

    private func replace(with page: ProviderChildPage) {
        buffer.reset(epoch: page.epoch, rows: page.rows, hasOlder: page.hasOlder)
        start = page.start
        end = page.end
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
        let family = store.folded
        if let parent = family.parent(of: agent), let ref = parent.ref {
            let title = family.title(of: parent)
            Button {
                router.back(to: ref)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.turn.left.up")
                    Text("来自：\(title)")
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
            .accessibilityLabel("来自 \(title)，打开上级会话")
        }
    }
}
