// Adapted from monocode/mobile/src/features/sessions/EmptySession.tsx and
// monocode/mobile/src/features/sessions/Composer.tsx (MIT, Copyright (c) 2026 Nick); the workspace choice is adapted from
// monocode/mobile/src/features/workspace/WorkspaceMenu.tsx (MIT, Copyright (c) 2026 Nick and contributors).
import PaseoCore
import SwiftUI

struct NewConversationView: View {
    let request: Router.NewConversation

    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    private enum Phase {
        case loading
        case failed(String)
        case loaded(LaunchOptions)
    }

    @State private var phase = Phase.loading
    /// The host the conversation starts on; its projects, scenes and providers follow it.
    @State private var hostID: UUID?
    @State private var projectID: String?
    @State private var profileID: String?

    @State private var providers: [ProviderInfo] = []
    @State private var providersLoading = false
    @State private var providersError: String?
    @State private var providersReload = 0

    @State private var providerID: String?
    @State private var modelID: String?
    @State private var modeID: String?
    @State private var thinkingID: String?
    /// The remembered choice and starred models, shared by every way of starting a chat.
    @State private var launch = LaunchPreferences.load()
    @State private var showsModels = false

    @State private var prompt = ""
    @State private var isCreating = false
    @State private var failure: String?
    @State private var workspace = WorkspaceSelection()
    @State private var sendIdentity = SendIdentity<LaunchRequest>()

    var body: some View {
        Group {
            switch phase {
            case .loading:
                VStack(spacing: 16) {
                    ProgressView(connection == .connected ? "正在加载…" : "正在连接\(hostName.map { " \($0)" } ?? "")…")
                    if store.enabledHosts.count > 1 { hostMenu }
                }
            case .failed(let message):
                ContentUnavailableView {
                    Label("无法加载", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("重试") { Task { await loadOptions() } }
                    if store.enabledHosts.count > 1 { hostMenu }
                }
            case .loaded(let options):
                form(options).disabled(isCreating)
            }
        }
        .navigationTitle("新建对话")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                // An in-flight create can't be abandoned and sent again under a fresh key.
                Button("取消") { dismiss() }.disabled(isCreating)
            }
            if isCreating {
                ToolbarItem(placement: .confirmationAction) {
                    ProgressView()
                }
            }
        }
        .interactiveDismissDisabled(isCreating)
        .failureAlert($failure)
        .sheet(isPresented: $showsModels) {
            if let provider {
                ModelPicker(providerId: provider.id, provider: provider, selected: modelID, preferences: $launch) {
                    profileID = nil
                    choose(provider.id, $0, modeID)
                }
            }
        }
        .onAppear {
            if hostID == nil { hostID = request.hostID ?? defaultHost }
        }
        .task(id: "\(hostID?.uuidString ?? "")#\(connection == .connected)") {
            // Opened while still connecting (e.g. right after launch): load once connected.
            guard connection == .connected else { return }
            if case .loaded = phase { return }
            await loadOptions()
        }
    }

    // MARK: - Host

    private var session: HostSession? { hostID.flatMap { store.sessions[$0] } }
    private var connection: AppStore.Connection { session?.connection ?? .idle }
    private var hostName: String? { session?.host.name }
    private var canStandalone: Bool { session?.server?.canStandalone == true }

    /// The default host if it's enabled and connected, else the first connected one.
    private var defaultHost: UUID? {
        let connected = store.enabledSessions.filter { $0.connection == .connected }.map(\.id)
        if let id = store.activeHostID, connected.contains(id) { return id }
        return connected.first ?? store.activeHostID ?? store.enabledHosts.first?.id
    }

    /// Projects, scenes and providers are per host, so switching starts the choices over.
    private var hostMenu: some View {
        Menu {
            Picker("主机", selection: Binding(get: { hostID }, set: { switchHost(to: $0) })) {
                ForEach(store.enabledHosts) { host in
                    let state = store.sessions[host.id]?.connection
                    Text(state == .connected ? host.name : "\(host.name)（未连接）").tag(Optional(host.id))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "desktopcomputer").font(.caption)
                Text(hostName ?? "选择主机")
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .accessibilityLabel("主机：\(hostName ?? "未选择")")
    }

    private func switchHost(to id: UUID?) {
        guard id != hostID else { return }
        hostID = id
        projectID = nil
        profileID = nil
        providers = []
        workspace = WorkspaceSelection()
        choose(nil)
        phase = .loading
    }

    // MARK: - Empty conversation

    private func form(_ options: LaunchOptions) -> some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 28) {
                    intro(options.projects)
                    if !options.profiles.isEmpty {
                        profileSection(options.profiles)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height * 0.8)
                .padding(.vertical, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer(options)
        }
        .task(id: "\(hostID?.uuidString ?? "")#\(projectID ?? "")#\(canStandalone)#\(providersReload)") {
            let project = options.projects.first { $0.id == projectID }
            if project != nil || canStandalone { await loadProviders(cwd: project?.path) }
        }
    }

    /// "要做点什么？" with the project under it; tapping the project picks another.
    private func intro(_ projects: [ProjectInfo]) -> some View {
        let project = projects.first { $0.id == projectID }
        let titles = ProjectInfo.menuTitles(for: projects)
        let title = project.flatMap { titles[$0.id] }
        return VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 6)
            Text("要做点什么？")
                .font(.title2.weight(.semibold))
            // With several Macs, choose where it runs first; the project list below is that host's.
            if store.enabledHosts.count > 1 { hostMenu }
            Menu {
                Picker("项目", selection: $projectID) {
                    if canStandalone { Text("无项目").tag(nil as String?) }
                    ForEach(projects) { project in
                        Text(titles[project.id] ?? project.name).tag(Optional(project.id))
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(project?.name ?? (canStandalone ? "无项目" : "选择项目"))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                }
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
            }
            .accessibilityLabel("项目：\(title ?? (canStandalone ? "无项目" : "未选择"))")
            WorkspacePicker(hostID: hostID, project: project, selection: $workspace)
            if let project {
                Text(PathDisplay.abbreviated(project.path))
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 32)
            }
        }
    }

    private func profileSection(_ profiles: [LaunchProfile]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("场景")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ProfileCard(
                        title: "自定义",
                        notes: "手动选择提供方和模型",
                        caption: nil,
                        isSelected: profileID == nil
                    ) {
                        profileID = nil
                    }
                    ForEach(profiles) { profile in
                        let usable = usableProviders.contains { $0.id == profile.provider }
                        ProfileCard(
                            title: profile.name,
                            notes: profile.notes ?? "",
                            caption: usable || providersLoading ? caption(for: profile) : "提供方不可用",
                            isSelected: profileID == profile.id
                        ) {
                            profileID = profile.id
                            choose(profile.provider, profile.model, profile.modeId, profile.thinkingOptionId)
                        }
                        .disabled(!usable)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Composer

    /// The composer docked at the bottom; its send circle starts the conversation.
    private func composer(_ options: LaunchOptions) -> some View {
        VStack(spacing: 8) {
            statusLine
            ComposerBar(
                text: $prompt,
                placeholder: "发消息…",
                canSend: canCreate,
                isBusy: isCreating,
                onSend: { Task { await create(options) } },
                onStop: {}
            ) {
                settingsMenu
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    /// Connection and provider state, else a one-line summary of what the conversation will use.
    @ViewBuilder private var statusLine: some View {
        if isCreating {
            Text("正在创建对话并发送…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if connection != .connected {
            Label("未连接到\(hostName.map { "“\($0)”" } ?? " Paseo")，连接后才能新建对话", systemImage: "wifi.slash")
                .font(.footnote)
                .foregroundStyle(.orange)
        } else if providersLoading && usableProviders.isEmpty {
            HStack(spacing: 8) {
                ProgressView()
                Text("正在加载提供方…").foregroundStyle(.secondary)
            }
            .font(.footnote)
        } else if usableProviders.isEmpty {
            HStack(spacing: 8) {
                Text(providersError ?? "没有可用的提供方").foregroundStyle(.secondary)
                Button("重试") { providersReload += 1 }
            }
            .font(.footnote)
        } else if let provider {
            HStack(spacing: 6) {
                ProviderMark(provider: ModelReference.mark(provider: provider.id, baseProvider: provider.baseProvider, model: modelID), size: 15)
                Text(settingsSummary(provider)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func settingsSummary(_ provider: ProviderInfo) -> String {
        let mode = provider.modes.first { $0.id == modeID }?.label
        let thinking = model?.thinkingOptions.first { $0.id == thinkingID }?.label
        return [provider.label, model?.label, mode, thinking].compactMap { $0 }.joined(separator: " · ")
    }

    /// The "+" menu: provider, model, mode and thinking overrides (picking one switches the scene to 自定义).
    @ViewBuilder private var settingsMenu: some View {
        if usableProviders.isEmpty {
            Button(providersLoading ? "正在加载提供方…" : "重试加载提供方") { providersReload += 1 }
                .disabled(providersLoading)
        } else {
            Menu {
                Picker("提供方", selection: custom(\.providerID, set: { chooseProvider($0) })) {
                    ForEach(usableProviders) { option in
                        let mark = ModelReference.mark(provider: option.id, baseProvider: option.baseProvider)
                        Label { Text(option.label) } icon: { ProviderMenuIcon.image(for: mark) }
                            .tag(option.id)
                    }
                }
            } label: {
                Label("提供方：\(provider?.label ?? "未选择")", systemImage: "server.rack")
            }
            if let provider {
                Button {
                    showsModels = true
                } label: {
                    Label("模型：\(ModelName.display(modelID) ?? "未选择")", systemImage: "cpu")
                }
                if !provider.modes.isEmpty {
                    Menu {
                        Picker("模式", selection: custom(\.modeID, set: { choose(providerID, modelID, $0, thinkingID) })) {
                            ForEach(provider.modes) { Text($0.label).tag($0.id) }
                        }
                    } label: {
                        Label("模式：\(provider.modes.first { $0.id == modeID }?.label ?? "默认")", systemImage: "dial.medium")
                    }
                }
                if let thinking = model?.thinkingOptions, !thinking.isEmpty {
                    Menu {
                        Picker("思考", selection: custom(\.thinkingID, set: { choose(providerID, modelID, modeID, $0) })) {
                            ForEach(thinking) { Text($0.label).tag($0.id) }
                        }
                    } label: {
                        Label("思考：\(thinking.first { $0.id == thinkingID }?.label ?? "默认")", systemImage: "brain")
                    }
                }
            }
        }
    }

    // MARK: - Selection

    private var usableProviders: [ProviderInfo] { providers.filter(\.isUsable) }
    private var provider: ProviderInfo? { usableProviders.first { $0.id == providerID } }
    private var model: ModelInfo? { provider?.models.first { $0.id == modelID } }

    private var canCreate: Bool {
        connection == .connected && store.allowsMutations && !isCreating && provider != nil && workspaceSendable
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 当前目录 always sends; any other choice needs the host to support it (no silent fallback).
    private var workspaceSendable: Bool {
        if projectID == nil { return canStandalone }
        guard workspace.mode != .directory else { return true }
        guard let hostID, store.canChooseWorkspace(on: hostID) else { return false }
        return workspace.isSendable
    }

    /// A picker binding that switches the scene to 自定义 when the user changes it.
    private func custom(_ value: KeyPath<NewConversationView, String?>, set: @escaping (String) -> Void) -> Binding<String> {
        Binding(
            get: { self[keyPath: value] ?? "" },
            set: { profileID = nil; set($0) }
        )
    }

    /// Selects a provider, then a model, mode and thinking option; anything missing or not offered
    /// by the provider falls back to that provider's defaults.
    private func choose(_ provider: String?, _ model: String? = nil, _ mode: String? = nil, _ thinking: String? = nil) {
        let chosen = usableProviders.first { $0.id == provider } ?? usableProviders.first
        let choice = chosen.map { LaunchPreferences.resolve($0, model: model, mode: mode, thinking: thinking) } ?? LaunchChoice()
        providerID = choice.provider
        modelID = choice.model
        modeID = choice.mode
        thinkingID = choice.thinking
    }

    /// Another provider: what it was last started with here, else its defaults.
    private func chooseProvider(_ id: String) {
        let choice = launch.choice(among: usableProviders.filter { $0.id == id })
        choose(id, choice.model, choice.mode, choice.thinking)
    }

    private func caption(for profile: LaunchProfile) -> String {
        let provider = providers.first { $0.id == profile.provider }
        let model = provider?.models.first { $0.id == profile.model }
        return [provider?.label ?? profile.provider, model?.label ?? profile.model]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    // MARK: - Loading

    private func loadOptions() async {
        phase = .loading
        guard let host = hostID else { return }
        do {
            let options = try await store.launchOptions(on: host)
            // The user may have switched hosts meanwhile; a late answer belongs to the old one.
            guard !Task.isCancelled, host == hostID else { return }
            projectID = request.projectKey == "paseo:standalone" && canStandalone ? nil : defaultProject(in: options.projects)?.id
            phase = .loaded(options)
        } catch {
            guard !Task.isCancelled, host == hostID else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    /// The requested project, else the project of the most recently updated conversation, else the first.
    private func defaultProject(in projects: [ProjectInfo]) -> ProjectInfo? {
        guard let session else { return projects.first }
        return ProjectInfo.defaultSelection(in: projects, agents: session.agents.values,
                                            on: session.id, projectKey: request.projectKey)
    }

    /// Providers can still be starting up; retry a few times until some are usable.
    private func loadProviders(cwd: String?) async {
        providers = []
        providersError = nil
        providersLoading = true
        guard let host = hostID else { return }
        for attempt in 0...3 {
            do {
                let loaded = try await store.providers(on: host, cwd: cwd)
                // Switched hosts (or projects) meanwhile: this answer is for the old choice.
                guard !Task.isCancelled, host == hostID else { return }
                providers = loaded
                providersError = nil
            } catch {
                if Task.isCancelled || host != hostID { return }
                providersError = error.localizedDescription
            }
            let settled = providersError == nil && !providers.contains { $0.status == "loading" } && !usableProviders.isEmpty
            if settled || attempt == 3 { break }
            try? await Task.sleep(for: .seconds(1.5))
            if Task.isCancelled { return }
        }
        providersLoading = false

        if let profile = phaseProfile {
            choose(profile.provider, profile.model, profile.modeId, profile.thinkingOptionId)
        } else if providerID == nil {
            // First load: the one default every new chat starts from.
            let choice = launch.choice(among: providers)
            choose(choice.provider, choice.model, choice.mode, choice.thinking)
        } else {
            choose(providerID, modelID, modeID, thinkingID)
        }
    }

    private var phaseProfile: LaunchProfile? {
        guard case .loaded(let options) = phase else { return nil }
        return options.profiles.first { $0.id == profileID }
    }

    // MARK: - Create

    private func create(_ options: LaunchOptions) async {
        guard canCreate, let hostID, let provider else { return }
        let project = options.projects.first { $0.id == projectID }
        isCreating = true
        defer { isCreating = false }
        do {
            var launchRequest = LaunchRequest(
                project: project,
                provider: provider.id,
                model: modelID,
                modeId: modeID,
                thinkingOptionId: thinkingID,
                prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                workspace: project == nil ? .standalone : workspace.choice
            )
            // The daemon's acknowledgement of this exact send didn't match: never reissue it.
            if sendIdentity.isBlocked(for: launchRequest) {
                throw BridgeError.runtime("上次发送的确认不一致，可能已经建好。请回到列表刷新确认；如需重发，请先修改内容或选择。")
            }
            launchRequest.idempotencyKey = sendIdentity.key(for: launchRequest)
            let ref: AgentRef
            do {
                ref = try await store.createConversation(launchRequest, on: hostID)
                sendIdentity.reset()
            } catch {
                if SendIdentity<LaunchRequest>.isNoReplay(error) { sendIdentity.block() }
                throw error
            }
            var fresh = LaunchPreferences.load()
            fresh.remember(LaunchChoice(provider: provider.id, model: modelID, mode: modeID, thinking: thinkingID))
            fresh.save()
            Haptics.play(.success)
            router.open(ref)
            dismiss()
        } catch {
            Haptics.play(.warning)
            failure = failureText(error)
        }
    }
}

/// A selectable 场景 card.
private struct ProfileCard: View {
    let title: String
    let notes: String
    let caption: String?
    let isSelected: Bool
    let action: () -> Void

    @ScaledMetric private var height = 132.0
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                if !notes.isEmpty {
                    Text(notes)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                if let caption {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(14)
            .frame(width: 190, height: height, alignment: .topLeading)
            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2)
            }
            .opacity(isEnabled ? 1 : 0.5)
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
