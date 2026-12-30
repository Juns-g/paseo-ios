// Adapted from monocode/mobile/src/features/sessions/Composer.tsx and
// monocode/mobile/src/features/sessions/LiveSessions.tsx (MIT, Copyright (c) 2026 Nick)
// and paseo/packages/app/src/agent-stream/view.tsx and composer/index.tsx (queue track; Apache-2.0,
// Copyright (c) 2025-present Mohamed Boudra). The queue's pause and the steer hint follow the Paseo fork
// of Monocode (98f900c1, 24630f8f; MIT). The photo attachments' limits follow monocode's attachments.ts
// (see ImageAttachments.swift).
import PaseoCore
import PhotosUI
import SwiftUI

// MARK: - Bottom panel

/// Archived notice, the pending approval or question, a usage-limit notice and the composer,
/// floating over the thread.
struct BottomPanel: View {
    let agent: AgentSummary
    let draft: ConversationDraft
    @Environment(AgentActions.self) private var actions
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(spacing: 8) {
            // A parent's sub-agents, as the official app's track over its composer.
            SubAgentsPill(agent: agent)
            if agent.isArchived {
                HStack {
                    Label("此会话已归档", systemImage: "archivebox")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消归档") { actions.unarchive(agent) }
                        .buttonStyle(.glass)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
            }
            // Cached requests may already be answered; wait for the daemon's list. An answered card
            // hides at once; a request that comes back under the same id gets a fresh card.
            if store.session(for: agent)?.agentsAreLive == true, let ref = agent.ref, let prompt = prompts.first {
                card(for: prompt.request, of: ref, queued: prompts.count - 1)
                    .id(prompt.token)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if let limit = usageLimit {
                UsageLimitCard(info: limit)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            Composer(agent: agent, draft: draft)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        .animation(.snappy, value: prompts.map(\.token))
    }

    private var prompts: [(request: PermissionRequest, token: String)] { store.openPrompts(for: agent) }

    @ViewBuilder private func card(for request: PermissionRequest, of ref: AgentRef, queued: Int) -> some View {
        if request.kind == "question", request.questions != nil {
            QuestionCard(ref: ref, request: request, queued: queued)
        } else {
            ApprovalCard(ref: ref, request: request, queued: queued)
        }
    }

    /// The agent stopped on a plan or rate limit (not a stale error from an earlier turn).
    private var usageLimit: SessionErrorInfo? {
        guard agent.bucket == .failed, !agent.isRunning, let text = agent.lastError else { return nil }
        let info = SessionError.classify(text)
        return info.kind == .usageLimit ? info : nil
    }
}

// MARK: - Composer

/// A fold replaces the navigation hierarchy. The draft and in-flight send belong to the
/// host and conversation, so the replacement cannot lose input or send it a second time.
typealias ConversationDraft = ComposerDraft<ImageAttachment>

/// The timer is local to the receipt; long sends do not re-layout the timeline every second.
private struct SendReceipt: View {
    let submission: ConversationDraft.Submission
    var timeline: TimelineModel?
    var failed = false
    var onRestore: () -> Void = {}
    var onRetry: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                let echoed = timeline.map { submission.hasEcho(in: $0.buffer) } ?? false
                if !echoed, !submission.text.isEmpty {
                    Text(verbatim: String(submission.text.prefix(150))).lineLimit(1).font(.subheadline)
                }
                HStack(spacing: 6) {
                    if failed {
                        Label("未获确认", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    } else {
                        TimelineView(.periodic(from: submission.started, by: 1)) { context in
                            let elapsed = Int(context.date.timeIntervalSince(submission.started))
                            Text(elapsed < 3 ? progress : "等待主机确认 · \(elapsed) 秒")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    let count = submission.attachments.count + submission.images.count
                    if count > 0 { Label("\(count)", systemImage: "paperclip").foregroundStyle(.secondary) }
                }
                .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if failed {
                Button("合并草稿", action: onRestore)
                Button("重试", action: onRetry)
            }
        }
        .font(.footnote)
        .buttonStyle(.glass)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }

    private var progress: String {
        if submission.decision == .serverQueue { return "正在加入队列…" }
        return submission.images.isEmpty ? "正在发送…" : "正在发送图片…"
    }
}

private struct Composer: View {
    let agent: AgentSummary
    @Bindable var draft: ConversationDraft
    @Environment(AppStore.self) private var store
    @AppStorage(Pref.sendBehavior) private var behavior = SendBehavior.steer
    @State private var providers: [ProviderInfo] = []
    @State private var launch = LaunchPreferences.load()
    @State private var showsModels = false
    @State private var sendHint: String?
    @State private var hintSequence = 0
    @State private var showsPhotoPicker = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var focusRequest = 0

    var body: some View {
        VStack(spacing: 8) {
            if let ref = agent.ref, let session = store.session(for: agent) {
                if let queue = session.serverQueues[ref.agentId], !queue.items.isEmpty || queue.error != nil {
                    ServerQueueShelf(ref: ref, queue: queue, interrupt: behavior == .interrupt,
                                     canAct: store.allowsMutations && session.connection == .connected && !agent.isArchived,
                                     onEdit: restore, onResult: showSendHint)
                }
                if let queue = store.queues[ref] {
                    QueueShelf(ref: ref, queue: queue, isRunning: agent.isRunning,
                               needsManualSend: session.server?.hasServerQueue == true, onEdit: edit, onResult: showSendHint)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            if let submission = draft.pending {
                SendReceipt(submission: submission, timeline: agent.ref.flatMap { store.timeline(for: $0) })
            } else if let failed = draft.failed, let ref = agent.ref {
                SendReceipt(submission: failed, failed: true, onRestore: { draft.restore(); focusRequest += 1 },
                            onRetry: { if let retry = draft.retry() { submit(retry, to: ref) } })
                    .disabled(draft.isSending)
            } else if let sendHint {
                Label(sendHint, systemImage: "checkmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .transition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if !draft.images.isEmpty {
                AttachmentStrip(images: draft.images) { removed in draft.images.removeAll { $0.id == removed.id } }
                    .transition(.opacity)
            }
            if !draft.sourceAttachments.isEmpty {
                Button("\(draft.sourceAttachments.count) 个附件 · 移除", systemImage: "paperclip") { draft.sourceAttachments = [] }
                    .font(.footnote)
            }
            ComposerBar(
                text: $draft.text,
                placeholder: placeholder,
                showsStop: agent.isRunning && trimmed.isEmpty && draft.images.isEmpty && draft.sourceAttachments.isEmpty,
                canSend: draft.failed == nil && (!trimmed.isEmpty || !draft.images.isEmpty || !draft.sourceAttachments.isEmpty),
                isBusy: draft.isSending,
                flagsPlus: (contextUsage ?? 0) > 0.85,
                alternateTitle: behavior.alternateTitle(isRunning: agent.isRunning, hasPendingPermission: !agent.pendingPermissions.isEmpty),
                onAlternate: { send(alternate: true) },
                focusRequest: focusRequest,
                onSend: { send(alternate: false) },
                onStop: stop
            ) {
                plusMenu
            }
        }
        .animation(.snappy, value: agent.ref.flatMap { store.queues[$0] })
        .animation(.easeOut(duration: 0.25), value: sendHint)
        .animation(.snappy, value: draft.images.map(\.id))
        .failureAlert($draft.failure)
        .sheet(isPresented: $showsModels) {
            ModelPicker(providerId: agent.provider, provider: provider, selected: agent.model, preferences: $launch) {
                change(.model, to: $0)
            }
        }
        .photosPicker(
            isPresented: $showsPhotoPicker,
            selection: $pickedPhotos,
            maxSelectionCount: max(1, ImageAttachments.maxCount - draft.images.count),
            matching: .images
        )
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            draft.isPerformingAction = true
            Task {
                defer { draft.isPerformingAction = false }
                let result = await ImageAttachments.load(items, held: draft.images)
                draft.images += result.added
                if let problem = result.problem { draft.failure = problem }
            }
        }
        // 编辑后重发 / a prompt restored after a rewind: into the field, never sent by itself.
        .onChange(of: agent.ref.flatMap { store.composerFills[$0]?.id }, initial: true) {
            guard let ref = agent.ref, let fill = store.composerFills[ref] else { return }
            store.consumeComposerFill(ref, id: fill.id)
            draft.text = fill.apply(to: draft.text)
            focusRequest += 1
        }
        .task(id: agent.provider) {
            providers = (try? await store.session(for: agent)?.providers(cwd: agent.cwd)) ?? []
        }
    }

    private var placeholder: String {
        if draft.pending != nil { return "可继续输入下一条…" }
        if agent.isArchived { return "发消息（会取消归档）" }
        if agent.isRunning { return behavior.runningPlaceholder }
        return "发消息…"
    }

    // MARK: Send / stop

    private var trimmed: String { draft.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send(alternate: Bool) {
        // One send at a time: a second tap mustn't allocate an id or decide again while the first runs.
        guard !draft.isSending else { return }
        guard let ref = agent.ref else {
            draft.failure = "不知道这个会话在哪台主机上"
            return
        }
        let decision = store.decide(ref, behavior: behavior, alternate: alternate)
        guard let submission = draft.begin(alternate: alternate, decision: decision) else { return }
        submit(submission, to: ref)
    }

    private func submit(_ submission: ConversationDraft.Submission, to ref: AgentRef) {
        draft.failure = nil
        sendHint = nil
        Haptics.play(.light)
        Task {
            do {
                let result = try await store.submit(submission.text, to: ref, decision: submission.decision,
                    images: submission.images.map(\.outgoing), attachments: submission.attachments, messageId: submission.id)
                draft.succeed()
                showSendHint(result)
            } catch {
                draft.fail()
                draft.failure = failureText(error)
            }
        }
    }

    /// A queued message back in the composer (whatever was typed stays in front of it).
    private func edit(_ queued: String) {
        draft.text = trimmed.isEmpty ? queued : "\(draft.text)\n\(queued)"
    }

    private func restore(_ queued: QueuedDraft) {
        edit(queued.text)
        draft.sourceAttachments += queued.attachments
    }

    private func showSendHint(_ result: AppStore.SubmitResult) {
        switch result {
        case .sent: sendHint = "已发送"
        case .accepted: sendHint = "主机已接受消息"
        case .queued: sendHint = "已加入队列"
        }
        hintSequence += 1
        let sequence = hintSequence
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if hintSequence == sequence { sendHint = nil }
        }
    }

    private func stop() {
        perform(.warning) {
            guard let ref = agent.ref else { return }
            try await store.cancel(ref)
        }
    }

    private func perform(_ haptic: Haptics.Kind, _ action: @escaping () async throws -> Void) {
        guard !draft.isSending else { return }
        draft.isPerformingAction = true
        draft.failure = nil
        Haptics.play(haptic)
        Task {
            defer { draft.isPerformingAction = false }
            do { try await action() } catch { draft.failure = failureText(error) }
        }
    }

    // MARK: "+" menu: context, mode, model, thinking

    private var provider: ProviderInfo? { providers.first { $0.id == agent.provider } }
    private var model: ModelInfo? { provider?.models.first { $0.id == agent.model } }

    private var hasSettings: Bool {
        contextUsage != nil || agent.modes.count > 1 || (agent.model != nil || !(provider?.models.isEmpty ?? true)) || (model?.thinkingOptions.count ?? 0) > 1
    }

    @ViewBuilder private var plusMenu: some View {
        Button {
            showsPhotoPicker = true
        } label: {
            Label("照片", systemImage: "photo")
        }
        .disabled(draft.pending != nil || draft.failed != nil || draft.images.count >= ImageAttachments.maxCount)
        if !hasSettings {
            Button {} label: { Text(providers.isEmpty ? "正在加载…" : "没有可调整的设置") }
                .disabled(true)
        }
        if let usage = contextUsage {
            Button {} label: {
                Label("上下文已使用 \(Int((usage * 100).rounded()))%", systemImage: "gauge.with.dots.needle.50percent")
            }
            .disabled(true)
        }
        if agent.modes.count > 1 {
            Menu {
                ForEach(agent.modes) { mode in
                    ChoiceButton(title: mode.label, selected: mode.id == agent.modeId) { change(.mode, to: mode.id) }
                }
            } label: {
                Label("模式：\(agent.modeLabel ?? "未设置")", systemImage: "dial.medium")
            }
        }
        if agent.model != nil || !(provider?.models.isEmpty ?? true) {
            Button {
                showsModels = true
            } label: {
                Label("模型：\(ModelName.display(agent.model) ?? "未设置")", systemImage: "cpu")
            }
        }
        if let options = model?.thinkingOptions, options.count > 1 {
            let current = options.first { $0.id == agent.thinkingOptionId }
            Menu {
                ForEach(options) { option in
                    ChoiceButton(title: option.label, selected: option.id == agent.thinkingOptionId) { change(.thinking, to: option.id) }
                }
            } label: {
                Label("思考：\(current?.label ?? "默认")", systemImage: "brain")
            }
        }
    }

    private func change(_ setting: PaseoBridge.AgentSetting, to id: String) {
        guard id != current(setting) else { return }
        perform(.light) { try await store.set(setting, to: id, for: agent) }
    }

    private func current(_ setting: PaseoBridge.AgentSetting) -> String? {
        switch setting {
        case .mode: agent.modeId
        case .model: agent.model
        case .thinking: agent.thinkingOptionId
        }
    }

    private var contextUsage: Double? {
        guard let used = agent.contextUsedTokens, let max = agent.contextMaxTokens, max > 0 else { return nil }
        return min(used / max, 1)
    }
}

// MARK: - Queue

/// Messages waiting for the end of the running turn, over the composer: each can steer the turn
/// now, go back to the composer, or be dropped. A stop or a failure holds the queue until 继续.
private struct QueueShelf: View {
    let ref: AgentRef
    let queue: FollowUpQueue
    let isRunning: Bool
    let needsManualSend: Bool
    let onEdit: (String) -> Void
    let onResult: (AppStore.SubmitResult) -> Void
    @Environment(AppStore.self) private var store
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if let sending = queue.inFlight {
                row(sending, isSending: true)
            }
            ForEach(queue.items) { row($0, isSending: false) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .failureAlert($failure)
    }

    @ViewBuilder private var header: some View {
        HStack(spacing: 6) {
            if needsManualSend {
                Label("升级前的本机队列 · 请手动发送", systemImage: "pause.circle")
            } else {
                switch queue.paused {
                case .failed?:
                    Label("有消息未能发送", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                case .stopped?:
                    Label("队列已在停止后暂停", systemImage: "pause.circle")
                case nil:
                    Label("排队 \(queue.items.count + (queue.inFlight == nil ? 0 : 1)) 条，回合结束后依次发送", systemImage: "text.line.first.and.arrowtriangle.forward")
                }
            }
            Spacer(minLength: 8)
            if !needsManualSend, let paused = queue.paused {
                Button(paused == .failed ? "重试" : "继续") {
                    Haptics.play(.light)
                    store.resumeQueue(ref)
                }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func row(_ message: QueuedMessage, isSending: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(message.text)
                    .font(.subheadline)
                    .lineLimit(2)
                if let error = message.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isSending {
                ProgressView().controlSize(.small)
            } else {
                // Into the running turn, or (after a stop) as the next turn.
                Button(isRunning ? "引导" : "发送") { steer(message) }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.glass)
                    .disabled(queue.inFlight != nil)
                    .accessibilityLabel(isRunning ? "立即引导当前回合" : "立即发送")
                Menu {
                    Button("编辑", systemImage: "pencil") {
                        if let text = store.editQueued(message.id, of: ref) { onEdit(text) }
                    }
                    Button("移除", systemImage: "xmark", role: .destructive) { store.removeQueued(message.id, of: ref) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.footnote.weight(.semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .accessibilityLabel("更多")
            }
        }
    }

    private func steer(_ message: QueuedMessage) {
        Haptics.play(.light)
        Task {
            do {
                onResult(try await store.sendQueuedNow(message.id, of: ref))
            } catch {
                failure = failureText(error)
            }
        }
    }
}

private struct ServerQueueShelf: View {
    let ref: AgentRef
    let queue: ServerQueue
    let interrupt: Bool
    let canAct: Bool
    let onEdit: (QueuedDraft) -> Void
    let onResult: (AppStore.SubmitResult) -> Void
    @Environment(AppStore.self) private var store
    @State private var busy: String?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(queue.held ? "主机队列已暂停" : "主机队列 · \(queue.items.count) 条",
                      systemImage: queue.held ? "pause.circle" : "text.line.first.and.arrowtriangle.forward")
                Spacer()
                if queue.held, let first = queue.promotableItem {
                    Button("继续") { promote(first) }.disabled(!enabled)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            if let error = queue.error {
                Text(error).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(queue.items) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let sender = item.sender { Text(sender).font(.caption).foregroundStyle(.secondary) }
                        if !item.text.isEmpty { Text(item.text).font(.subheadline).lineLimit(2) }
                        if item.attachmentCount > 0 {
                            Label("\(item.attachmentCount) 个附件", systemImage: "paperclip").font(.caption)
                        }
                        if let provider = item.providerSwitch {
                            Text("发送时切换到 \(provider)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if item.dispatching || busy == item.id {
                        ProgressView().controlSize(.small)
                    } else {
                        if queue.promotableItem?.id == item.id {
                            Button("立即发送") { promote(item) }
                                .buttonStyle(.glass)
                                .font(.footnote)
                                .disabled(!enabled)
                        }
                        Menu {
                            if item.canEdit {
                                Button("编辑", systemImage: "pencil") {
                                    perform(item) { onEdit(try await store.withdrawServerQueue(item.id, of: ref, edit: true)) }
                                }
                            }
                            Button("移除", systemImage: "xmark", role: .destructive) {
                                perform(item) { _ = try await store.withdrawServerQueue(item.id, of: ref, edit: false) }
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 28, height: 28)
                                .contentShape(.rect)
                        }
                        .accessibilityLabel("更多")
                        .disabled(!enabled)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .failureAlert($failure)
    }

    private var enabled: Bool { canAct && queue.isCurrent && busy == nil }

    private func promote(_ item: ServerQueue.Item) {
        perform(item) { onResult(try await store.promoteServerQueue(item.id, of: ref, interrupt: interrupt)) }
    }

    private func perform(_ item: ServerQueue.Item, _ action: @escaping () async throws -> Void) {
        guard enabled else { return }
        busy = item.id
        Task {
            defer { busy = nil }
            do { try await action() } catch { failure = failureText(error) }
        }
    }
}

// MARK: - Model choices

/// The current model stays visible even if the host no longer lists it.
struct ModelPicker: View {
    let providerId: String
    let provider: ProviderInfo?
    let selected: String?
    @Binding var preferences: LaunchPreferences
    let pick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let models = provider?.models ?? []
        let current = models.first { $0.id == selected }
        let choices = models.filter {
            $0.id != selected && ModelReference.matches(query, id: $0.id, label: $0.label, aliases: $0.aliases ?? [])
        }
        let arranged = preferences.arrange(choices, of: providerId)
        NavigationStack {
            List {
                if let selected {
                    Section("当前模型") {
                        modelRow(id: selected, label: current?.label ?? selected, aliases: current?.aliases ?? [], current: true)
                        if current != nil { favoriteButton(selected) }
                    }
                }
                if !arranged.favorites.isEmpty {
                    Section("收藏") { options(arranged.favorites) }
                }
                if !arranged.others.isEmpty {
                    Section("可选模型") { options(arranged.others) }
                } else if arranged.favorites.isEmpty, !query.isEmpty {
                    Text("没有匹配的模型").foregroundStyle(.secondary)
                }
            }
            .searchable(text: $query, prompt: "搜索模型或线路")
            .navigationTitle("模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(role: .close) { dismiss() } }
            }
        }
    }

    private func options(_ models: [ModelInfo]) -> some View {
        ForEach(models) { option in
            Button {
                pick(option.id)
                dismiss()
            } label: {
                modelRow(id: option.id, label: option.label, aliases: option.aliases ?? [])
            }
            .buttonStyle(.plain)
        }
    }

    private func modelRow(id: String, label: String, aliases: [String], current: Bool = false) -> some View {
        let mark = ModelReference.mark(provider: providerId, baseProvider: provider?.baseProvider, model: id, aliases: aliases)
        return HStack(alignment: .top, spacing: 10) {
            if ProviderArt.art(for: mark) != nil {
                ProviderMark(provider: mark, size: 16)
            } else {
                Image(systemName: "cpu").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(label).fixedSize(horizontal: false, vertical: true)
                if id != label {
                    Text(id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if current { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
        }
        .contentShape(.rect)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func favoriteButton(_ id: String) -> some View {
        let starred = preferences.isFavorite(id, of: providerId)
        return Button(starred ? "取消收藏当前模型" : "收藏当前模型", systemImage: starred ? "star.slash" : "star") {
            var fresh = LaunchPreferences.load()
            fresh.toggleFavorite(id, of: providerId)
            fresh.save()
            preferences = fresh
            Haptics.play(.light)
        }
    }
}
