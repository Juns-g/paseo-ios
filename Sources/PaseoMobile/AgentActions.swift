import PaseoCore
import SwiftUI
import UIKit

/// The actions on one conversation, shared by list swipes, context menus and the
/// conversation header. Prompts (rename, tags, delete) are presented once at the root.
@Observable @MainActor
final class AgentActions {
    var renaming: AgentSummary?
    var labeling: AgentSummary?
    var deleting: AgentSummary?
    var folderPrompt: AgentFolderPrompt?
    var disbandingFolder: AgentFolderGroup?
    var folderFailure: AgentFolderWriteFailure?
    var failure: String?

    @ObservationIgnored weak var store: AppStore?

    func run(_ success: Haptics.Kind = .success, _ action: @escaping (AppStore) async throws -> Void) {
        guard let store else { return }
        Task {
            do {
                try await action(store)
                Haptics.play(success)
            } catch let report as AgentFolderWriteFailure {
                Haptics.play(.warning)
                folderFailure = report
            } catch {
                // A swipe or menu action in a read-only session is skipped quietly (and logged).
                guard let text = failureText(error) else { return }
                Haptics.play(.warning)
                failure = text
            }
        }
    }

    func togglePinned(_ agent: AgentSummary) {
        guard let store else { return }
        let pinned = store.isPinned(agent)
        run(.light) { try await $0.setPinned(!pinned, agent) }
    }

    func toggleRead(_ agent: AgentSummary) {
        run(.light) { store in
            if agent.isUnread { try await store.markRead(agent) } else { try await store.markUnread(agent) }
        }
    }

    func archive(_ agent: AgentSummary) {
        run { try await $0.archive(agent) }
    }

    func unarchive(_ agent: AgentSummary) {
        run { try await $0.unarchive(agent) }
    }

    func copyID(_ agent: AgentSummary) {
        UIPasteboard.general.string = agent.id
        Haptics.play(.success)
        Haptics.play(.light)
    }

    func hide(_ agent: AgentSummary) {
        store?.hide(agent)
        Haptics.play(.light)
    }
}

/// Menu items for a conversation; used in context menus and the conversation header.
struct AgentMenuItems: View {
    let agent: AgentSummary
    var listDetails: ListRowDetails? = nil
    @Environment(AppStore.self) private var store
    @Environment(AgentActions.self) private var actions

    var body: some View {
        Section {
            if (listDetails?.canPin ?? store.canPin(agent)), agent.workspaceId != nil, !agent.isArchived {
                let pinned = listDetails?.isPinned ?? store.isPinned(agent)
                Button(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin") { actions.togglePinned(agent) }
            }
            if agent.isUnread {
                Button("标为已读", systemImage: "envelope.open") { actions.toggleRead(agent) }
            } else if listDetails?.canMarkUnread ?? store.canMarkUnread(agent) {
                Button("标为未读", systemImage: "envelope.badge") { actions.toggleRead(agent) }
            }
        }
        Section {
            AgentFolderMenuItems(agent: agent)
            Button("重命名", systemImage: "pencil") { actions.renaming = agent }
            Button("添加标签", systemImage: "tag") { actions.labeling = agent }
            Button("复制 ID", systemImage: "doc.on.doc") { actions.copyID(agent) }
            Button("在此设备隐藏", systemImage: "eye.slash") { actions.hide(agent) }
        }
        Section {
            if agent.isArchived {
                Button("取消归档", systemImage: "tray.and.arrow.up") { actions.unarchive(agent) }
            } else {
                Button("归档", systemImage: "archivebox") { actions.archive(agent) }
            }
            Button("删除…", systemImage: "trash", role: .destructive) { actions.deleting = agent }
        }
    }
}

/// Rename / add-tag prompts, the delete confirmation and error alerts for `AgentActions`.
struct AgentActionPrompts: ViewModifier {
    @Bindable var actions: AgentActions

    func body(content: Content) -> some View {
        content
            // Same small sheet as 添加标签: an alert's text field renders off-centre.
            .sheet(item: $actions.renaming) { agent in
                RenameSheet(agent: agent) { name in
                    actions.run { try await $0.rename(agent, to: name) }
                }
            }
            .sheet(item: $actions.labeling) { agent in
                LabelSheet(agent: agent) { labels in
                    actions.run { try await $0.addLabels(labels, to: agent) }
                }
            }
            // An alert, not a confirmation dialog: this one has no source view to pop from (it can be
            // started from a row, a menu or the conversation header), and a centred alert is the
            // system's form for a destructive confirmation.
            .alert("删除会话？", isPresented: presence(\.deleting), presenting: actions.deleting) { agent in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    actions.run(.warning) { try await $0.delete(agent) }
                }
            } message: { agent in
                Text("“\(agent.displayTitle)”及其记录会从守护进程中永久删除，无法恢复。只想收起它可以改用归档。")
            }
            .sheet(item: $actions.folderPrompt) { AgentFolderPromptView(prompt: $0) }
            .alert("解散文件夹？", isPresented: presence(\.disbandingFolder), presenting: actions.disbandingFolder) { group in
                Button("取消", role: .cancel) {}
                Button("解散", role: .destructive) {
                    actions.run { try await $0.editFolder(group.key, .disband) }
                }
            } message: { group in
                Text("“\(group.folder.name)”中的会话会移出文件夹，仍可在原项目中打开。")
            }
            .sheet(item: $actions.folderFailure) { AgentFolderFailureView(report: $0) }
            .failureAlert($actions.failure)
    }

    private func presence<Value>(_ keyPath: ReferenceWritableKeyPath<AgentActions, Value?>) -> Binding<Bool> {
        Binding(get: { actions[keyPath: keyPath] != nil }, set: { if !$0 { actions[keyPath: keyPath] = nil } })
    }

}

/// Adds labels in the official `键=值` form, with the parse result shown as you type, in a small
/// sheet rather than an alert so the field, hint and existing labels lay out properly.
private struct LabelSheet: View {
    let agent: AgentSummary
    let add: ([String: String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("键=值，例如 优先级=高", text: $text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(save)
                } footer: {
                    Text(hint).foregroundStyle(isInvalid ? Color.orange : Color.secondary)
                }
                if !agent.labelTexts.isEmpty {
                    Section("现有标签") {
                        LabelChips(labels: agent.labelTexts)
                    }
                }
            }
            .navigationTitle("添加标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加", action: save).disabled(parsed == nil)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
        // iPad: a form-sized sheet instead of a stretched one.
        .presentationSizing(.form)
    }

    private var parsed: [String: String]? { try? AgentLabels.parse(text).get() }

    private var isInvalid: Bool {
        if case .failure(let error) = AgentLabels.parse(text), error != .empty { return true }
        return false
    }

    private var hint: String {
        switch AgentLabels.parse(text) {
        case .success(let labels):
            return "将添加：" + labels.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "、")
        case .failure(.missingValue(let label)):
            return "“\(label)”缺少“=值”。标签的格式是 键=值，多个用逗号分隔。"
        case .failure(.reservedKey(let key)):
            return "“\(key)”是守护进程保留的键。"
        case .failure(.empty):
            return "格式：键=值，多个用逗号分隔。标签保存在守护进程上，各设备同步；守护进程暂不支持删除标签。"
        }
    }

    private func save() {
        guard let parsed else { return }
        add(parsed)
        dismiss()
    }
}

/// Renames the conversation's Paseo title (the workspace name), prefilled with the current one.
private struct RenameSheet: View {
    let agent: AgentSummary
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $text)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(commit)
                } footer: {
                    Text(agent.workspaceId == nil ? "只改这个会话的名称。" : "改的是工作区标题，同一工作区的会话都会显示新名称。")
                }
            }
            .navigationTitle("重命名会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: commit).disabled(name.isEmpty || name == agent.displayTitle)
                }
            }
            .onAppear {
                text = agent.displayTitle
                focused = true
            }
        }
        .presentationDetents([.medium])
        // iPad: a form-sized sheet instead of a stretched one.
        .presentationSizing(.form)
    }

    private var name: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func commit() {
        guard !name.isEmpty, name != agent.displayTitle else { return }
        save(name)
        dismiss()
    }
}
