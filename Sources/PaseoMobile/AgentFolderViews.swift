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
    @Environment(AppStore.self) private var store
    @Environment(AgentActions.self) private var actions

    var body: some View {
        let collapsed = store.isFolderCollapsed(group.key)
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
