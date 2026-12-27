import PaseoCore
import SwiftUI

struct ConversationView: View {
    let ref: AgentRef
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.isSplitLayout) private var isSplitLayout
    @State private var model: TimelineModel?
    @State private var owner = UUID()
    /// Folds, steps and long prompts the user toggled away from their default.
    @State private var flipped: Set<String> = []
    @State private var errorDetail: Detail<String>?
    @State private var metrics: Detail<TranscriptAction.Footer>?
    /// This conversation's Markdown images, and the one open full screen.
    @State private var images = TranscriptImageLoader()
    @State private var viewing: Detail<String>?
    @State private var showsChanges = false
    /// The composer panel's top edge in global coordinates; it moves with the keyboard.
    @State private var panelTop: CGFloat?
    /// The safe area in global coordinates: below the header and connection banner, and beside the
    /// iPad's floating sidebar. The composer is laid out in it, so the transcript column uses it too.
    @State private var contentFrame: CGRect?

    var body: some View {
        let title = agent.map { store.folded.title(of: $0) } ?? "会话"
        // A ZStack (not a Group) keeps its own frame inside the safe area, so its top edge is
        // where the header ends even though the transcript inside ignores the safe area.
        ZStack {
            if store.sessions[ref.hostID] == nil {
                // Its host was disabled or removed while the conversation was open.
                ContentUnavailableView {
                    Label("主机未启用", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                } description: {
                    Text("在 设置 › 主机 中启用这台主机后再打开这个会话。")
                } actions: {
                    Button("管理主机") { router.showsSettings = true }
                        .buttonStyle(.glassProminent)
                }
            } else if let model = shownModel, !showsSkeleton(model) {
                transcript(model)
            } else {
                SkeletonThread().padding(18)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .readableColumn()
                    .overlay { coldOpenLine }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { contentFrame = $0 }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // On the phone the composer takes the bottom edge; the tab bar comes back with the list.
        .toolbar(isSplitLayout ? .automatic : .hidden, for: .tabBar)
        .toolbar {
            if let agent {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(title).font(.headline).lineLimit(1)
                        HStack(spacing: 4) {
                            ProviderMark(provider: agent.providerMark(in: store), size: 14)
                            Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("更多", systemImage: "ellipsis") {
                        Section {
                            Button("改动", systemImage: "plusminus") { showsChanges = true }
                            // Shortcuts to the 文件 / 终端 tabs, in this conversation's directory.
                            Button("文件", systemImage: "folder") { router.openTool(.files, at: WorkspacePlace(agent: agent, hostID: ref.hostID)) }
                            Button("终端", systemImage: "apple.terminal") { router.openTool(.terminal, at: WorkspacePlace(agent: agent, hostID: ref.hostID)) }
                        }
                        AgentMenuItems(agent: agent)
                    }
                }
            }
        }
        .overlay(alignment: .top) { ConnectionBanner(hostID: ref.hostID) }
        // A sub-agent says whose it is, and goes back there.
        .safeAreaInset(edge: .top, spacing: 0) {
            if let agent { ParentAgentPill(agent: agent) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let agent {
                // The cards and composer share the transcript's readable column on a wide iPad.
                BottomPanel(agent: agent, draft: router.draft(for: ref))
                    .readableColumn()
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { panelTop = $0 }
            }
        }
        .sheet(item: $errorDetail) { SessionErrorSheet(text: $0.value) }
        .sheet(isPresented: $showsChanges) {
            if let agent { NavigationStack { ChangesView(ref: ref, cwd: agent.cwd) } }
        }
        .fullScreenCover(item: $viewing) { TranscriptImageViewer(source: $0.value, loader: images) }
        // Images asked for while the host was offline load once it's back.
        .onChange(of: store.sessions[ref.hostID]?.connection == .connected) { _, connected in
            if connected { images.resume() }
        }
        .sheet(item: $metrics) { detail in
            let footer = detail.value
            TurnMetricsSheet(model: footer.model, duration: footer.duration, summary: footer.summary ?? WorkSummary(),
                             completedAt: footer.completedAt, contextUsed: agent?.contextUsedTokens.map(Int.init), contextMax: agent?.contextMaxTokens.map(Int.init))
        }
        // Keyed by the host's session: turning the host off and on again (a new session) reopens
        // the conversation on it, and opening it while the host is off loads once it is back.
        .task(id: store.sessions[ref.hostID].map(ObjectIdentifier.init)) {
            #if DEBUG
            TranscriptBench.shared.opened()
            #endif
            router.claim(ref, owner: owner)
            LastPlaceStore.remember(ref)
            images.attach(store: store, ref: ref)
            model = store.timeline(for: ref)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "PaseoQueueSample") { store.seedQueueForScreenshot(ref) }
            #endif
            await store.open(ref)
        }
        .onDisappear { router.release(ref, owner: owner, store: store) }
        .onChange(of: agent, initial: true) { _, current in
            guard let current, store.sessions[ref.hostID]?.agentsAreLive == true else { return }
            LiveActivityCenter.shared.viewing(current)
        }
    }

    @ViewBuilder
    private func transcript(_ model: TimelineModel) -> some View {
        #if DEBUG
        if TranscriptBench.renderer == "legacy" {
            TimelineList(ref: ref, model: model, isRunning: isRunning)
        } else {
            nativeTranscript(model)
        }
        #else
        nativeTranscript(model)
        #endif
    }

    /// Rows scroll under the glass header and composer; the safe area becomes content insets.
    private func nativeTranscript(_ model: TimelineModel) -> some View {
        GeometryReader { proxy in
            TranscriptHost(
                ref: ref, model: model, images: images, isRunning: isRunning, modelName: ModelName.display(agent?.model), waiting: waiting,
                latestTurnFailed: agent?.bucket == .failed,
                insets: insets(proxy), flipped: $flipped,
                onError: { errorDetail = Detail(value: $0) },
                onMetrics: { metrics = Detail(value: $0) },
                onImage: { viewing = Detail(value: $0) },
                onFirstContent: {
                    #if DEBUG
                    TranscriptBench.shared.firstContent(model: model) { [store, ref] in store.markSentForScreenshot(ref) }
                    #endif
                })
        }
        // Full screen, so the proxy reports the header, composer and keyboard as insets.
        .ignoresSafeArea()
    }

    /// The full-screen proxy doesn't report the composer's safe-area inset (and the header's or the
    /// floating sidebar's are not guaranteed either), so the edges are measured: the top and sides
    /// from the safe-area content frame, the bottom from the panel itself (which also follows the
    /// keyboard). The sides put the transcript column on the composer's centre line.
    private func insets(_ proxy: GeometryProxy) -> EdgeInsets {
        var insets = proxy.safeAreaInsets
        let full = proxy.frame(in: .global)
        if let contentFrame {
            insets.top = max(insets.top, contentFrame.minY - full.minY)
            insets.leading = max(insets.leading, contentFrame.minX - full.minX)
            insets.trailing = max(insets.trailing, full.maxX - contentFrame.maxX)
        }
        if let panelTop {
            insets.bottom = max(insets.bottom, proxy.frame(in: .global).maxY - panelTop + 8)
        }
        return insets
    }

    /// The bench's detached copy while it streams, else the live timeline.
    private var shownModel: TimelineModel? {
        #if DEBUG
        if let bench = TranscriptBench.shared.override { return bench }
        #endif
        return model
    }

    private var isRunning: Bool {
        #if DEBUG
        if TranscriptBench.shared.override != nil { return true }
        #endif
        return agent?.isRunning ?? false
    }

    /// The live line says so while an approval or a question waits.
    private var waiting: TranscriptInput.Waiting? {
        guard let request = agent?.pendingPermissions.first else { return nil }
        return request.kind == "question" ? .question(request.title) : .approval(request.title)
    }

    /// No cached rows yet and the tail is still on its way.
    private func showsSkeleton(_ model: TimelineModel) -> Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PaseoShowSkeleton") { return true }
        #endif
        return model.buffer.rows.isEmpty && !model.isLive && model.error == nil
    }

    private var agent: AgentSummary? {
        store.agent(ref)
    }

    /// Nothing cached yet: say what the wait is for (the daemon may be resuming the agent).
    private var coldOpenLine: some View {
        let session = store.sessions[ref.hostID]
        let name = session?.host.name ?? "主机"
        let text = session?.connection == .connected ? "正在从“\(name)”加载…" : "等待连接“\(name)”…"
        return Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .accessibilityAddTraits(.updatesFrequently)
    }

    /// "运行中 · claude-opus · 计划模式": state only when it matters, then model and mode.
    private var subtitle: String {
        guard let agent else { return "" }
        let state: String? = switch agent.bucket {
        case .running: "运行中"
        case .needsInput: "等待你处理"
        case .failed: "出错"
        case .attention, .done: agent.isArchived ? "已归档" : nil
        }
        return [state, ModelName.display(agent.model) ?? agent.provider, agent.modeLabel].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A sheet's payload.
struct Detail<Value>: Identifiable {
    let id = UUID()
    let value: Value
}

/// The earlier SwiftUI thread, kept in DEBUG builds as the benchmark baseline
/// (`-PaseoTranscript legacy`). Its inputs are only the timeline model and whether the latest
/// turn is open, so list-wide agent updates never re-render a long conversation.
private struct TimelineList: View {
    let ref: AgentRef
    let model: TimelineModel
    let isRunning: Bool
    @Environment(AppStore.self) private var store
    @AppStorage(Pref.expandWorkByDefault) private var expandByDefault = false
    /// Blocks the user flipped away from the default.
    @State private var flipped: Set<String> = []
    @State private var isAtBottom = true

    var body: some View {
        let items = model.items(isLatestTurnOpen: isRunning)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if model.buffer.hasOlder {
                        OlderLoader(model: model, firstID: items.first?.id) { firstID in
                            await store.loadOlder(ref)
                            // Keep the item that was on top in place after prepending.
                            if let firstID { proxy.scrollTo(firstID, anchor: .top) }
                        }
                    }
                    if let error = model.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    if showsSkeleton {
                        SkeletonThread()
                    }
                    ForEach(showsSkeleton ? [] : items) { item in
                        TimelineItemView(item: item, isExpanded: isExpanded(item.id)) { toggle(item.id) }
                            .equatable()
                            #if DEBUG
                            .onAppear { TranscriptBench.shared.firstContent(model: model) }
                            #endif
                    }
                    if isRunning, let waiting = waitingActivity(after: items.last) {
                        LiveActivity(activity: waiting.text, since: waiting.since)
                            .font(.subheadline)
                            .id(Self.waitingID)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                        .onAppear { isAtBottom = true }
                        .onDisappear { isAtBottom = false }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.buffer.rows.last) {
                // Follow the live turn only while the user is reading the bottom.
                if isAtBottom { proxy.scrollTo(Self.bottomID, anchor: .bottom) }
            }
        }
    }

    /// No cached rows yet and the tail is still on its way.
    private var showsSkeleton: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PaseoShowSkeleton") { return true }
        #endif
        return model.buffer.rows.isEmpty && !model.isLive && model.error == nil
    }

    /// While a turn runs with no live work block at the bottom (just sent, or replying),
    /// one line says so; a live block shows its own activity instead.
    private func waitingActivity(after last: TimelineItem?) -> (text: String, since: Double?)? {
        switch last {
        case .work(let block) where block.isLive:
            return nil
        case .row(let row) where row.kind == .assistant:
            return ("正在回复…", nil)
        default:
            let prompt = model.buffer.rows.last { $0.kind == .user }
            return ("正在思考…", prompt?.time)
        }
    }

    private var defaultExpanded: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PaseoExpandWork") { return true }
        #endif
        return expandByDefault
    }

    private func isExpanded(_ id: String) -> Bool {
        flipped.contains(id) != defaultExpanded
    }

    private func toggle(_ id: String) {
        if flipped.contains(id) { flipped.remove(id) } else { flipped.insert(id) }
    }

    private static let bottomID = "timeline-bottom"
    private static let waitingID = "timeline-waiting"
}

private struct OlderLoader: View {
    let model: TimelineModel
    /// The top item before loading, to scroll back to.
    let firstID: String?
    let load: (String?) async -> Void

    var body: some View {
        HStack {
            Spacer()
            if model.isLoadingOlder {
                ProgressView()
            } else {
                Button("加载更早的消息") { Task { await load(firstID) } }
                    .font(.footnote)
            }
            Spacer()
        }
        .task(id: firstID) {
            // Auto-load when scrolled to the top; the button covers failures.
            guard model.isLive, model.error == nil else { return }
            await load(firstID)
        }
    }
}
