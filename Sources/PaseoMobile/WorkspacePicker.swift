// Adapted from monocode-native/mobile/src/features/workspace/WorkspaceMenu.tsx and ComposerWorkspace.tsx (MIT, Copyright (c) 2026 Nick and contributors); modes follow paseo/packages/app/src/composer/draft/workspace-tab.tsx (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra).
import PaseoCore
import SwiftUI

/// Where a new conversation starts, as the user picked it. `.directory` sends no workspace at all.
struct WorkspaceSelection: Hashable {
    enum Mode: Hashable { case directory, newWorktree, existingWorktree, workspace }

    var mode = Mode.directory
    var branchName = ""
    var baseBranch = ""
    var worktreePath: String?
    var workspaceID: String?

    /// Inline message while the new-worktree names are invalid; nil otherwise.
    var problem: String? {
        guard mode == .newWorktree else { return nil }
        return WorktreeSpec.problem(branchName: branchName, baseBranch: baseBranch)
    }

    /// Whether the selection is complete enough to send.
    var isSendable: Bool {
        switch mode {
        case .directory: true
        case .newWorktree: problem == nil
        case .existingWorktree: worktreePath != nil
        case .workspace: workspaceID != nil
        }
    }

    /// What goes in `LaunchRequest.workspace`.
    var choice: WorkspaceChoice? {
        switch mode {
        case .directory: nil
        case .newWorktree: WorktreeSpec.choice(branchName: branchName, baseBranch: baseBranch)
        case .existingWorktree: worktreePath.map { .existingWorktree(path: $0) }
        case .workspace: workspaceID.map { .workspace(id: $0) }
        }
    }
}

/// The compact "当前目录" pill under the project; opens a sheet with the ways to start.
/// Shows nothing until the daemon's options have loaded (or if it can't choose a workspace).
struct WorkspacePicker: View {
    let hostID: UUID?
    let project: ProjectInfo?
    @Binding var selection: WorkspaceSelection

    @Environment(AppStore.self) private var store
    @State private var options: WorktreeOptions?
    @State private var choices: [WorkspaceOption] = []
    @State private var showSheet = false

    @State private var loadedFor: String?

    private var supported: Bool { hostID.map(store.canChooseWorkspace(on:)) ?? false }

    /// A chosen workspace stays visible (and blocks sending) even if the host stops offering it, so the
    /// user can wait or pick 当前目录 themselves; it never silently becomes the project directory.
    private var available: Bool {
        options != nil && (supported || selection.mode != .directory)
    }

    private var scope: String { "\(hostID?.uuidString ?? "")#\(project?.id ?? "")" }

    var body: some View {
        Group {
            if available, let options {
                Button {
                    Haptics.play(.light)
                    showSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch").font(.caption)
                        Text(summary).lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(selection.mode == .directory ? Color.secondary : Color.accentColor)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("工作区：\(summary)")
                .sheet(isPresented: $showSheet) {
                    WorkspaceSheet(selection: $selection, options: options, choices: choices)
                        .presentationDetents([.medium, .large])
                }
                if !supported, selection.mode != .directory {
                    Label("该主机暂不支持所选工作区", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }
        }
        // Also re-runs once the host's server info arrives (it may still be connecting on open). Only a new
        // host or project resets the choice; the capability coming and going keeps it.
        .task(id: "\(scope)#\(supported)") {
            if loadedFor != scope {
                selection = WorkspaceSelection()
                options = nil
                choices = []
                loadedFor = scope
            }
            guard let hostID, let project, supported, options == nil else { return }
            // Failures just leave the picker hidden: the conversation starts in the project directory.
            async let worktrees = try? await store.worktreeOptions(on: hostID, cwd: project.path)
            async let workspaces = try? await store.workspaceChoices(on: hostID, projectId: project.id)
            let (loadedOptions, loadedChoices) = await (worktrees, workspaces)
            guard !Task.isCancelled, loadedFor == scope else { return }
            choices = loadedChoices ?? []
            options = loadedOptions ?? WorktreeOptions(isGit: false)
        }
    }

    private var summary: String {
        switch selection.mode {
        case .directory:
            return "当前目录"
        case .newWorktree:
            let name = selection.branchName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "新建 worktree" : "新建 worktree · \(name)"
        case .existingWorktree:
            let info = options?.worktrees.first { $0.path == selection.worktreePath }
            return "worktree · \(info.map(WorkspaceSheet.name(of:)) ?? "未选择")"
        case .workspace:
            return "工作区 · \(choices.first { $0.id == selection.workspaceID }?.title ?? "未选择")"
        }
    }
}

private struct WorkspaceSheet: View {
    @Binding var selection: WorkspaceSelection
    let options: WorktreeOptions
    let choices: [WorkspaceOption]

    @Environment(\.dismiss) private var dismiss

    static func name(of info: WorktreeInfo) -> String {
        info.branchName ?? URL(fileURLWithPath: info.path).lastPathComponent
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("当前目录", caption: "在项目目录里直接开始", mode: .directory)
                    if options.isGit {
                        row("新建 worktree", caption: "发送消息时创建", mode: .newWorktree)
                        if selection.mode == .newWorktree { newWorktreeFields }
                        if !options.worktrees.isEmpty {
                            row("已有 worktree", caption: "\(options.worktrees.count) 个", mode: .existingWorktree)
                        }
                    }
                    if !choices.isEmpty {
                        row("加入已有工作区", caption: "\(choices.count) 个", mode: .workspace)
                    }
                }
                if selection.mode == .existingWorktree {
                    Section("选择 worktree") {
                        ForEach(options.worktrees) { info in
                            item(Self.name(of: info), caption: PathDisplay.abbreviated(info.path), selected: selection.worktreePath == info.path) {
                                selection.worktreePath = info.path
                            }
                        }
                    }
                }
                if selection.mode == .workspace {
                    Section("选择工作区") {
                        ForEach(choices) { choice in
                            item(choice.title, caption: caption(of: choice), selected: selection.workspaceID == choice.id) {
                                selection.workspaceID = choice.id
                            }
                        }
                    }
                }
            }
            .navigationTitle("工作区")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private func row(_ title: String, caption: String, mode: WorkspaceSelection.Mode) -> some View {
        item(title, caption: caption, selected: selection.mode == mode) {
            selection.mode = mode
            if mode == .existingWorktree, selection.worktreePath == nil { selection.worktreePath = options.worktrees.first?.path }
            if mode == .workspace, selection.workspaceID == nil { selection.workspaceID = choices.first?.id }
        }
    }

    private func item(_ title: String, caption: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.play(.light)
            action()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var newWorktreeFields: some View {
        TextField("分支名（可选）", text: $selection.branchName)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        Picker("基线分支", selection: $selection.baseBranch) {
            Text("默认").tag("")
            ForEach(options.branches, id: \.self) { Text($0).tag($0) }
        }
        if let hint = options.baseRef ?? options.currentBranch {
            Text("默认基于 \(hint)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let problem = selection.problem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }

    private func caption(of choice: WorkspaceOption) -> String {
        var parts: [String] = []
        if let branch = choice.branch { parts.append(branch) }
        else { parts.append(choice.kind == "worktree" ? "worktree" : "目录") }
        if let at = choice.activityAt {
            // Milliseconds since the epoch, or seconds from older daemons.
            let date = Date(timeIntervalSince1970: at > 1e11 ? at / 1000 : at)
            parts.append(CompactTime.string(for: date))
        }
        return parts.joined(separator: " · ")
    }
}
