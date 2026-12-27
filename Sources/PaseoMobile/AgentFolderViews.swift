import PaseoCore
import SwiftUI

enum AgentFolderPrompt: Identifiable {
    case move(AgentSummary)
    case rename(AgentFolderGroup)
    case color(AgentFolderGroup)

    var id: String {
        switch self {
        case .move(let agent): "move:\(agent.key)"
        case .rename(let folder): "rename:\(folder.id)"
        case .color(let folder): "color:\(folder.id)"
        }
    }
}

struct AgentFolderMenuItems: View {
    let agent: AgentSummary
    @Environment(AppStore.self) private var store
    @Environment(AgentActions.self) private var actions

    var body: some View {
        if store.canEditFolder(of: agent) {
            Button("移入文件夹…", systemImage: "folder") { actions.folderPrompt = .move(agent) }
            if agent.folder != nil {
                Button("移出文件夹", systemImage: "folder.badge.minus") {
                    actions.run { try await $0.move(agent, to: .loose) }
                }
            }
        }
    }
}

struct AgentFolderHeader: View {
    let group: AgentFolderGroup
    let collapsed: Bool
    @Environment(AppStore.self) private var store
    @Environment(AgentActions.self) private var actions

    var body: some View {
        Button {
            withAnimation(.snappy) { store.setFolderCollapsed(!collapsed, group.key) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(AgentFolderTint.color(for: group.folder))
                Text(group.folder.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(group.count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(group.count) 个会话")
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
            .padding(.top, 2)
        }
        .buttonStyle(.plain)
        .accessibilityValue(collapsed ? "已折叠" : "已展开")
        .contextMenu {
            if store.canEditFolder(group.key) {
                Button("重命名文件夹", systemImage: "pencil") { actions.folderPrompt = .rename(group) }
                Button("更改颜色", systemImage: "paintpalette") { actions.folderPrompt = .color(group) }
                Button("解散文件夹", systemImage: "folder.badge.minus", role: .destructive) {
                    actions.disbandingFolder = group
                }
            }
        }
    }
}

struct AgentFolderPromptView: View {
    let prompt: AgentFolderPrompt
    @Environment(AppStore.self) private var store
    @Environment(AgentActions.self) private var actions
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [AgentFolderGroup]?
    @State private var loadError: String?
    @State private var retry = 0
    @State private var creating = false
    @State private var name = ""

    var body: some View {
        NavigationStack {
            switch prompt {
            case .move(let agent):
                if creating {
                    nameForm("新建文件夹") { name in move(agent, to: .new(name)) }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("返回") { creating = false } }
                        }
                } else {
                    moveList(agent)
                        .navigationTitle("移入文件夹")
                        .task(id: retry) { await loadChoices(agent) }
                }
            case .rename(let group):
                nameForm("重命名文件夹") { name in edit(group.key, .rename(name)) }
                    .onAppear { name = group.folder.name }
            case .color(let group):
                colorList(group)
            }
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
    }

    private func moveList(_ agent: AgentSummary) -> some View {
        List {
            Section(agent.title.map(TitleText.compact) ?? agent.displayTitle) {
                Button("新建文件夹", systemImage: "folder.badge.plus") {
                    name = ""
                    creating = true
                }
                .disabled(!store.canEditFolder(of: agent))
                if let choices {
                    ForEach(choices) { group in
                        Button {
                            move(agent, to: .existing(group.key))
                        } label: {
                            Label {
                                Text(group.folder.name)
                            } icon: {
                                Image(systemName: group.key == agent.folderKey ? "checkmark" : "folder.fill")
                                    .foregroundStyle(AgentFolderTint.color(for: group.folder))
                            }
                        }
                        .disabled(group.key == agent.folderKey || !store.canEditFolder(of: agent))
                    }
                } else if let loadError {
                    Text(loadError).font(.footnote).foregroundStyle(.secondary)
                    Button("重试") { retry += 1 }
                } else {
                    ProgressView("正在加载文件夹…")
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }

    private func loadChoices(_ agent: AgentSummary) async {
        loadError = nil
        do { choices = try await store.folderChoices(for: agent) }
        catch { if !Task.isCancelled { loadError = error.localizedDescription } }
    }

    private func nameForm(_ title: String, save: @escaping (String) -> Void) -> some View {
        Form { TextField("文件夹名称", text: $name).onSubmit { if let name = AgentFolder.validName(name) { save(name) } } }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !creating {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { if let name = AgentFolder.validName(name) { save(name) } }
                        .disabled(AgentFolder.validName(name) == nil)
                }
            }
    }

    private func colorList(_ group: AgentFolderGroup) -> some View {
        List {
            ForEach(AgentFolderTint.names.indices, id: \.self) { index in
                let selected = group.folder.customColor == nil && (group.folder.colorIndex ?? 0) == index
                Button {
                    edit(group.key, .color(index == 0 ? nil : index))
                } label: {
                    HStack {
                        Label {
                            Text(AgentFolderTint.names[index])
                        } icon: {
                            Circle().fill(AgentFolderTint.color(at: index)).frame(width: 16, height: 16)
                        }
                        Spacer()
                        if selected { Image(systemName: "checkmark") }
                    }
                }
                .disabled(!store.canEditFolder(group.key))
            }
        }
        .navigationTitle("更改颜色")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    }

    private func move(_ agent: AgentSummary, to destination: AgentFolderDestination) {
        dismiss()
        actions.run { try await $0.move(agent, to: destination) }
    }

    private func edit(_ key: AgentFolderKey, _ edit: AgentFolderEdit) {
        dismiss()
        actions.run { try await $0.editFolder(key, edit) }
    }
}

struct AgentFolderFailureView: View {
    let report: AgentFolderWriteFailure
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Text("已确认更新 \(report.confirmedCount) 个会话")
                if !report.failed.isEmpty { failures("更新未确认", report.failed) }
                if !report.refreshFailed.isEmpty { failures("重新读取失败", report.refreshFailed) }
            }
            .navigationTitle("文件夹更新结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationSizing(.form)
    }

    private func failures(_ title: String, _ entries: [AgentFolderWriteFailure.Entry]) -> some View {
        Section(title) {
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.id).font(.footnote.monospaced()).textSelection(.enabled)
                    Text(entry.error).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private enum AgentFolderTint {
    // Monocode's FOLDER_COLORS ordered by wire index, including the default at 0.
    static let names = ["默认", "蓝色", "珊瑚色", "黄色", "绿色", "粉色", "紫色", "青色", "橙色"]
    private static let palette: [(hue: Double, saturation: Double, lightness: Double)] = [
        (210, 0.08, 0.58), (211, 0.92, 0.62), (12, 0.80, 0.58),
        (45, 0.90, 0.55), (142, 0.55, 0.50), (330, 0.70, 0.62),
        (280, 0.55, 0.62), (175, 0.55, 0.48), (25, 0.85, 0.58),
    ]

    static func color(for folder: AgentFolder) -> Color {
        if let custom = folder.customColor, let rgb = UInt32(custom.dropFirst(), radix: 16) {
            return Color(hex: rgb)
        }
        return color(at: folder.colorIndex ?? 0)
    }

    static func color(at index: Int) -> Color {
        let hsl = palette[index]
        return Color(hueDegrees: hsl.hue, saturation: hsl.saturation, lightness: hsl.lightness)
    }
}

/// A dedicated view keeps folders reachable even if all their members are pinned,
/// grouped under parents, or outside the current project/status filter.
struct AgentFolderBrowser: View {
    let host: UUID?
    let close: () -> Void
    @Environment(AppStore.self) private var store
    @Environment(Router.self) private var router
    @State private var includeArchived = false
    @State private var loadingArchive = false

    var body: some View {
        let index = AgentFolderIndex(agents: store.allAgents + (includeArchived ? store.archivedAgents ?? [] : []),
                                     host: host, hidden: store.hiddenKeys)
        List {
            Section {
                addLink(index, to: nil)
                Toggle("显示已归档会话", isOn: $includeArchived)
                if loadingArchive { ProgressView("正在加载归档…") }
            } footer: {
                Text("文件夹按主机和项目区分。也可以左滑会话，选择「文件夹」来移动。")
            }
            if index.groups.isEmpty && !loadingArchive {
                ContentUnavailableView("暂无会话文件夹", systemImage: "folder",
                    description: Text("选择一个未分组的会话来创建文件夹。"))
            }
            ForEach(index.groups) { group in
                let members = index.members[group.key] ?? []
                Section {
                    DisclosureGroup {
                        ForEach(members, id: \.key) { agent in
                            Button {
                                if let ref = agent.ref { close(); router.open(ref) }
                            } label: {
                                Label(agent.displayTitle, systemImage: agent.isArchived ? "archivebox" : "bubble.left")
                                    .lineLimit(2)
                            }
                            .foregroundStyle(.primary)
                        }
                        if store.canEditFolder(group.key) { addLink(index, to: group) }
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.folder.name).font(.headline)
                                if let agent = members.first { Text(subtitle(agent)).font(.caption).foregroundStyle(.secondary) }
                            }
                        } icon: {
                            Image(systemName: "folder.fill").foregroundStyle(AgentFolderTint.color(for: group.folder))
                        }
                        .badge(group.count)
                    }
                }
            }
        }
        .navigationTitle("会话文件夹")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: includeArchived) {
            guard includeArchived else { return }
            loadingArchive = true
            defer { loadingArchive = false }
            if let host { await store.sessions[host]?.loadArchived() }
            else { await store.loadArchived() }
        }
    }

    private func subtitle(_ agent: AgentSummary) -> String {
        [agent.hostID.flatMap { store.sessions[$0]?.host.name }, agent.projectName].compactMap { $0 }.joined(separator: " · ")
    }

    private func addLink(_ index: AgentFolderIndex, to group: AgentFolderGroup?) -> some View {
        NavigationLink {
            FolderConversationPicker(group: group, index: index)
        } label: {
            Label(group == nil ? "新建文件夹" : "添加会话", systemImage: group == nil ? "folder.badge.plus" : "plus")
        }
    }
}

private struct FolderConversationPicker: View {
    let group: AgentFolderGroup?
    let index: AgentFolderIndex
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var name = ""
    @State private var selection: AgentRef?
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        let candidates = index.candidates(for: group)
        let selected = selection.flatMap { ref in candidates.first { $0.ref == ref } }
        let validName = AgentFolder.validName(name)
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = candidates.filter {
            needle.isEmpty || $0.displayTitle.localizedStandardContains(needle) || $0.projectName.localizedStandardContains(needle)
        }
        Form {
            if group == nil {
                Section { TextField("文件夹名称", text: $name) }
            }
            Section(group == nil ? "选择首个会话" : "选择同一项目的会话") {
                TextField("搜索会话或项目", text: $query)
                if matches.isEmpty {
                    Text(needle.isEmpty ? "没有未分组的会话" : "没有匹配的会话").foregroundStyle(.secondary)
                }
                ForEach(matches, id: \.key) { agent in
                    Button { selection = agent.ref } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(agent.displayTitle).lineLimit(2)
                                Text([agent.hostID.flatMap { store.sessions[$0]?.host.name }, agent.projectName]
                                    .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !store.canEditFolder(of: agent) {
                                Image(systemName: "lock").accessibilityLabel("主机离线或只读")
                            } else if selection == agent.ref {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .disabled(!store.canEditFolder(of: agent))
                }
            }
        }
        .disabled(saving)
        .navigationTitle(group?.folder.name ?? "新建文件夹")
        .navigationBarBackButtonHidden(saving)
        .interactiveDismissDisabled(saving)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView().accessibilityLabel("正在保存")
                } else {
                    Button(group == nil ? "创建" : "添加") {
                        guard let agent = selected, !saving else { return }
                        if let group { save(agent, to: .existing(group.key)) }
                        else if let validName { save(agent, to: .new(validName)) }
                    }
                    .disabled(selected.map { !store.canEditFolder(of: $0) } ?? true || (group == nil && validName == nil))
                }
            }
        }
        .alert("无法保存文件夹", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(failure ?? "") }
    }

    private func save(_ agent: AgentSummary, to destination: AgentFolderDestination) {
        saving = true
        Task {
            defer { saving = false }
            do {
                try await store.move(agent, to: destination)
                Haptics.play(.success)
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}
