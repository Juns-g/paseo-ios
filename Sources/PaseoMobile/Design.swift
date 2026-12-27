import PaseoCore
import SwiftUI
import UIKit

/// `@AppStorage` keys for on-device preferences (设置).
enum Pref {
    static let theme = "pref.theme"
    static let conversationFontSize = "pref.conversationFontSize"
    static let expandWorkByDefault = "pref.expandWorkByDefault"
    static let compactList = "pref.compactList"
    static let listGrouping = "pref.listGrouping"
    static let listSort = "pref.listSort"
    /// Before the queue: true steered, false interrupted. Read once by `migrate()`.
    static let steerWhileRunning = "pref.steerWhileRunning"
    /// `SendBehavior`: steer (default), interrupt or queue while a turn runs.
    static let sendBehavior = "pref.sendBehavior"
    static let autoReconnect = "pref.autoReconnect"
    static let haptics = "pref.haptics"
    /// The list's host filter: a host id, or empty for every enabled host.
    static let listHost = "pref.listHost"
    /// The list's project scope: a `scopedProjectKey`, or empty for every project.
    static let listProject = "pref.listProject"

    /// Carries the old steer toggle over to the send-behaviour choice.
    static func migrate(_ defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: sendBehavior) == nil, let steer = defaults.object(forKey: steerWhileRunning) as? Bool else { return }
        defaults.set((steer ? SendBehavior.steer : .interrupt).rawValue, forKey: sendBehavior)
    }
}

extension SendBehavior {
    var title: String {
        switch self {
        case .steer: "引导当前回合"
        case .interrupt: "中断并发送"
        case .queue: "排队发送"
        }
    }

    /// The composer's placeholder while a turn runs.
    var runningPlaceholder: String {
        switch self {
        case .steer: "补充说明，引导当前回合"
        case .interrupt: "发送将中断当前回合"
        case .queue: "排队，当前回合结束后发送"
        }
    }
}

enum ThemeChoice: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension ListOptions.Grouping: Identifiable {
    public var id: Self { self }

    var title: String {
        switch self {
        case .live: "进行中 / 已完成"
        case .project: "按项目"
        case .status: "按状态"
        case .none: "不分组"
        }
    }
}

extension ListOptions.Sort: Identifiable {
    public var id: Self { self }

    var title: String {
        switch self {
        case .activity: "最近活动"
        case .created: "创建时间"
        case .name: "名称"
        case .status: "状态"
        }
    }
}

extension ListOptions.Filter: Identifiable {
    public var id: Self { self }

    var title: String {
        switch self {
        case .all: "全部会话"
        case .running: "运行中"
        case .needsInput: "需要处理"
        case .unread: "未读"
        case .archived: "已归档"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .running: "bolt.horizontal"
        case .needsInput: "hand.raised"
        case .unread: "circle.fill"
        case .archived: "archivebox"
        }
    }
}

enum Haptics {
    enum Kind { case light, success, warning }

    @MainActor
    static func play(_ kind: Kind) {
        guard UserDefaults.standard.object(forKey: Pref.haptics) as? Bool ?? true else { return }
        switch kind {
        case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
}

/// Navigation and app-level sheets, so any screen (and DEBUG launch arguments) can drive them.
@Observable @MainActor
final class Router {
    struct NewConversation: Identifiable, Hashable {
        let id = UUID()
        /// Preselects this host and project (an `AgentSummary.projectKey` on that host).
        var hostID: UUID?
        var projectKey: String?
    }

    /// Conversations carry their host, so opening one never reaches another Mac's daemon. The phone
    /// pushes it; the iPad split view shows its last entry as the detail, so a resize keeps it open.
    var path: [AgentRef] = [] {
        didSet {
            // Keep unfinished sends available when switching threads. Drafts stay in memory.
            drafts = drafts.filter { ref, draft in
                path.contains(ref) || draft.isSending || draft.failure != nil || draft.failed != nil
            }
        }
    }
    @ObservationIgnored private var drafts: [AgentRef: ConversationDraft] = [:]
    func draft(for ref: AgentRef) -> ConversationDraft {
        if let existing = drafts[ref] { return existing }
        let draft = ConversationDraft()
        drafts[ref] = draft
        return draft
    }

    // A fold can mount the other navigation container before the old one disappears.
    @ObservationIgnored private var owners: [AgentRef: UUID] = [:]
    func claim(_ ref: AgentRef, owner: UUID) {
        owners[ref] = owner
    }
    func release(_ ref: AgentRef, owner: UUID, store: AppStore) {
        guard owners[ref] == owner else { return }
        owners[ref] = nil
        store.close(ref)
    }
    /// A single presenter lets “管理主机” and “新建对话” replace an open tool.
    enum Sheet: Identifiable, Hashable {
        case settings, newConversation(NewConversation), workspace(WorkspaceTool), overview
        var id: Self { self }
    }
    var sheet: Sheet?
    var showsSettings: Bool {
        get { sheet == .settings }
        set {
            if newValue { sheet = .settings }
            else if sheet == .settings { sheet = nil }
        }
    }
    var newConversation: NewConversation? {
        get { if case .newConversation(let request) = sheet { request } else { nil } }
        set { sheet = newValue.map(Sheet.newConversation) }
    }
    /// The iPad sidebar's visibility (it can be hidden with the sidebar button).
    var columnVisibility = NavigationSplitViewVisibility.automatic
    /// ⌘F: bumped to focus the list's search field.
    var searchRequests = 0
    /// The list's project scope (its host and project), kept here so ⌘N starts there too.
    var scope: NewConversation?
    /// ⌘⌥← / ⌘⌥→: the list steps to the previous or next project (-1 or +1) and clears it.
    var projectStep: Int?

    enum WorkspaceTool: Hashable { case files, terminal }
    var toolsHostID: UUID?
    var toolsPlace: WorkspacePlace?

    /// A conversation always hands the tool its own host and directory.
    func openTool(_ tool: WorkspaceTool, at place: WorkspacePlace) {
        toolsHostID = place.hostID
        toolsPlace = place
        sheet = .workspace(tool)
    }

    func openTool(_ tool: WorkspaceTool, on hostID: UUID?) {
        if let hostID, hostID != toolsHostID {
            toolsHostID = hostID
            toolsPlace = nil
        }
        sheet = .workspace(tool)
    }

    private func dismissTools() {
        switch sheet {
        case .workspace, .overview: sheet = nil
        default: break
        }
    }

    /// A new conversation in the list's project scope, else anywhere.
    func newConversationInScope() {
        newConversation = .init(hostID: scope?.hostID, projectKey: scope?.projectKey)
    }

    func open(_ ref: AgentRef) {
        dismissTools()
        path = [ref]
    }

    /// A sub-agent from its parent's conversation: on the phone it goes on top (back returns to the
    /// parent); on the iPad it becomes the detail.
    func push(_ ref: AgentRef) {
        if path.last != ref { path.append(ref) }
    }

    /// From a sub-agent to its parent: back, when the parent is just under it, else open the parent.
    func back(to parent: AgentRef) {
        if path.count >= 2, path[path.count - 2] == parent {
            path.removeLast()
        } else {
            path = [parent]
        }
    }

    /// The conversation shown as the iPad split view's detail (and the sidebar's selected row).
    var selection: AgentRef? {
        get { path.last }
        set { path = newValue.map { [$0] } ?? [] }
    }

    func focusSearch() {
        // Brings the sidebar out if it's hidden (or an overlay in portrait); see `SplitRoot`.
        dismissTools()
        columnVisibility = .all
        searchRequests += 1
    }
}

/// Small capsule tags for agent labels.
struct LabelChips: View {
    let labels: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(labels, id: \.self) { label in
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.6), in: .capsule)
            }
        }
        .lineLimit(1)
    }
}

extension View {
    /// Presents an action's error message as an alert.
    func failureAlert(_ message: Binding<String?>) -> some View {
        alert("操作失败", isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } })) {
            Button("好") {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}

extension EnvironmentValues {
    /// Inside the iPad's sidebar + detail layout (regular width), where sheets are centred cards.
    @Entry var isSplitLayout = false
}

extension View {
    /// The conversation's readable column on a wide iPad (centred, at most `ReadableColumn.maxWidth`),
    /// the full width elsewhere. Used by the composer panel and the loading skeleton; the UIKit
    /// transcript computes the same frame with `ReadableColumn.frame(in:leading:trailing:)` from the
    /// same safe area, so all three share one centre line.
    func readableColumn() -> some View {
        frame(maxWidth: ReadableColumn.maxWidth).frame(maxWidth: .infinity)
    }
}

/// What a failure alert says, or nil for a write the read-only (DEBUG automation) session refused:
/// that one is skipped silently and only logged, as opening a conversation already skips its read mark.
func failureText(_ error: Error) -> String? {
    BridgeError.isReadOnly(error) ? nil : error.localizedDescription
}
