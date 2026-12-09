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
                UsageLimitCard(info: limit) {
                    guard let ref = agent.ref else { return }
                    try await store.send("继续", to: ref, steer: false)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            Composer(agent: agent)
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

private struct Composer: View {
    let agent: AgentSummary
    @Environment(AppStore.self) private var store
    @AppStorage(Pref.sendBehavior) private var behavior = SendBehavior.steer
    @State private var text = ""
    @State private var isSending = false
    @State private var failure: String?
    @State private var providers: [ProviderInfo] = []
    @State private var launch = LaunchPreferences.load()
    /// The "sent to the running turn" note, by sequence so a newer one outlives an older timer.
    @State private var steerHint: Int?
    @State private var steers = 0
    @State private var images: [ImageAttachment] = []
    @State private var showsPhotoPicker = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var identity = SendIdentity<SendInput>()
    /// The decision of the send `identity` holds, reused when it is retried.
    @State private var sentDecision: SendBehavior.Decision?
    @State private var focusRequest = 0

    private struct SendInput: Hashable, Sendable {
        var text: String
        var images: [UUID]
        var alternate: Bool
    }

    var body: some View {
        VStack(spacing: 8) {
            if let ref = agent.ref, let queue = store.queues[ref] {
                QueueShelf(ref: ref, queue: queue, isRunning: agent.isRunning, onEdit: edit, onSteered: showSteerHint)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if steerHint != nil {
                Label("已引导到当前回合", systemImage: "checkmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .transition(.opacity)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            if !images.isEmpty {
                AttachmentStrip(images: images) { removed in images.removeAll { $0.id == removed.id } }
                    .transition(.opacity)
            }
            ComposerBar(
                text: $text,
                placeholder: placeholder,
                showsStop: agent.isRunning && trimmed.isEmpty && images.isEmpty,
                canSend: !trimmed.isEmpty || !images.isEmpty,
                isBusy: isSending,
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
        .animation(.easeOut(duration: 0.25), value: steerHint)
        .animation(.snappy, value: images.map(\.id))
        .failureAlert($failure)
        .photosPicker(
            isPresented: $showsPhotoPicker,
            selection: $pickedPhotos,
            maxSelectionCount: max(1, ImageAttachments.maxCount - images.count),
            matching: .images
        )
        .onChange(of: pickedPhotos) { _, items in
            guard !items.isEmpty else { return }
            pickedPhotos = []
            Task {
                let result = await ImageAttachments.load(items, held: images)
                images += result.added
                if let problem = result.problem { failure = problem }
            }
        }
        // 编辑后重发 / a prompt restored after a rewind: into the field, never sent by itself.
        .onChange(of: agent.ref.flatMap { store.composerFills[$0]?.id }, initial: true) {
            guard let ref = agent.ref, let fill = store.composerFills[ref] else { return }
            store.consumeComposerFill(ref, id: fill.id)
            text = fill.apply(to: text)
            focusRequest += 1
        }
        .task(id: agent.provider) {
            providers = (try? await store.session(for: agent)?.providers(cwd: agent.cwd)) ?? []
        }
    }

    private var placeholder: String {
        if agent.isArchived { return "发消息（会取消归档）" }
        if agent.isRunning { return behavior.runningPlaceholder }
        return "发消息…"
    }

    // MARK: Send / stop

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send(alternate: Bool) {
        // One send at a time: a second tap mustn't allocate an id or decide again while the first runs.
        guard !isSending else { return }
        guard let ref = agent.ref else {
            failure = "不知道这个会话在哪台主机上"
            return
        }
        let message = trimmed
        let held = images
        let input = SendInput(text: message, images: held.map(\.id), alternate: alternate)
        // A retry of the same send keeps its message id and the steer / interrupt / queue decided first.
        let decision = identity.existingKey(for: input) != nil
            ? (sentDecision ?? store.decide(ref, behavior: behavior, alternate: alternate))
            : store.decide(ref, behavior: behavior, alternate: alternate)
        let messageId = identity.key(for: input)
        sentDecision = decision
        perform(.light) {
            let result = try await store.submit(message, to: ref, decision: decision,
                                                images: held.map(\.outgoing), messageId: messageId)
            identity.reset()
            sentDecision = nil
            text = ""
            images.removeAll { image in held.contains { $0.id == image.id } }
            if result == .steered { showSteerHint() }
        }
    }

    /// A queued message back in the composer (whatever was typed stays in front of it).
    private func edit(_ queued: String) {
        text = trimmed.isEmpty ? queued : "\(text)\n\(queued)"
    }

    /// The message left the composer for the running turn; say where it went, briefly.
    private func showSteerHint() {
        steers += 1
        let id = steers
        steerHint = id
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if steerHint == id { steerHint = nil }
        }
    }

    private func stop() {
        perform(.warning) {
            guard let ref = agent.ref else { return }
            try await store.cancel(ref)
        }
    }

    private func perform(_ haptic: Haptics.Kind, _ action: @escaping () async throws -> Void) {
        isSending = true
        failure = nil
        Haptics.play(haptic)
        Task {
            defer { isSending = false }
            do { try await action() } catch { failure = failureText(error) }
        }
    }

    // MARK: "+" menu: context, mode, model, thinking

    private var provider: ProviderInfo? { providers.first { $0.id == agent.provider } }
    private var model: ModelInfo? { provider?.models.first { $0.id == agent.model } }

    private var hasSettings: Bool {
        contextUsage != nil || agent.modes.count > 1 || (provider?.models.count ?? 0) > 1 || (model?.thinkingOptions.count ?? 0) > 1
    }

    @ViewBuilder private var plusMenu: some View {
        Button {
            showsPhotoPicker = true
        } label: {
            Label("照片", systemImage: "photo")
        }
        .disabled(images.count >= ImageAttachments.maxCount)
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
        if let provider, provider.models.count > 1 {
            Menu {
                ModelChoices(provider: provider, selected: agent.model, preferences: $launch) { change(.model, to: $0) }
            } label: {
                Label("模型：\(model?.label ?? agent.model ?? "未设置")", systemImage: "cpu")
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
    let onEdit: (String) -> Void
    let onSteered: () -> Void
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
            switch queue.paused {
            case .failed?:
                Label("有消息未能发送", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            case .stopped?:
                Label("队列已在停止后暂停", systemImage: "pause.circle")
            case nil:
                Label("排队 \(queue.items.count + (queue.inFlight == nil ? 0 : 1)) 条，回合结束后依次发送", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            Spacer(minLength: 8)
            if let paused = queue.paused {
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
                if try await store.sendQueuedNow(message.id, of: ref) == .steered { onSteered() }
            } catch {
                failure = failureText(error)
            }
        }
    }
}

// MARK: - Model choices

/// A provider's models, starred ones first, with a star toggle for the current one. Stars stay on
/// this phone (`LaunchPreferences`), so they work on every host and in read-only mode.
struct ModelChoices: View {
    let provider: ProviderInfo
    let selected: String?
    @Binding var preferences: LaunchPreferences
    let pick: (String) -> Void

    var body: some View {
        let arranged = preferences.arrange(provider.models, of: provider.id)
        if arranged.favorites.isEmpty {
            options(provider.models)
        } else {
            Section("收藏") { options(arranged.favorites) }
            Section("全部模型") { options(arranged.others) }
        }
        if let selected, provider.models.contains(where: { $0.id == selected }) {
            let starred = preferences.isFavorite(selected, of: provider.id)
            Section {
                Button(starred ? "取消收藏当前模型" : "收藏当前模型", systemImage: starred ? "star.slash" : "star") {
                    // Re-read first: another screen may have changed them since this one loaded.
                    var fresh = LaunchPreferences.load()
                    fresh.toggleFavorite(selected, of: provider.id)
                    fresh.save()
                    preferences = fresh
                    Haptics.play(.light)
                }
            }
        }
    }

    private func options(_ models: [ModelInfo]) -> some View {
        ForEach(models) { option in
            ChoiceButton(title: option.label, selected: option.id == selected) { pick(option.id) }
        }
    }
}
