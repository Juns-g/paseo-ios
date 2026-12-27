// Adapted from monocode-native/mobile/src/features/workspace/WorkspaceDrawer.tsx, UnreadDot.tsx,
// projectColors.ts and ProjectPages.tsx, and monocode-native/src/app/shell/ProjectRail.tsx
// (MIT, Copyright (c) 2026 Nick and contributors).
import PaseoCore
import SwiftUI

extension ProjectColor {
    /// A project's colour from the desktop palette, keyed by the host's own project key.
    static func color(for projectKey: String) -> Color {
        let hsl = palette[index(for: projectKey)]
        return Color(hueDegrees: hsl.hue, saturation: hsl.saturation, lightness: hsl.lightness)
    }
}

extension Color {
    init(hueDegrees: Double, saturation: Double, lightness: Double) {
        let value = lightness + saturation * min(lightness, 1 - lightness)
        let brightnessSaturation = value == 0 ? 0 : 2 * (1 - lightness / value)
        self.init(hue: hueDegrees / 360, saturation: brightnessSaturation, brightness: value)
    }
}

/// A project's figure: its initial on its colour, as the rail's project tiles.
struct ProjectBadge: View {
    let project: ProjectSummary
    var size: CGFloat = 32

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(ProjectColor.color(for: project.projectKey).gradient)
            .frame(width: size, height: size)
            .overlay {
                Text(project.name.first.map { String($0).uppercased() } ?? "#")
                    .font(.system(size: size * 0.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }
}

/// The unread dot on the switcher's button, at its top right (Monocode's UnreadDot).
struct UnreadDot: View {
    var body: some View {
        Circle()
            .fill(Color.accentColor)
            .frame(width: 9, height: 9)
            .overlay { Circle().strokeBorder(Color(.systemBackground), lineWidth: 1.5) }
            .allowsHitTesting(false)
    }
}

/// What a project's conversations are doing, in the list rows' colours: orange while one waits for
/// the user, the accent while one works or is unread.
private struct ProjectCues: View {
    let project: ProjectSummary

    var body: some View {
        HStack(spacing: 6) {
            if project.needsInput > 0 {
                Label("\(project.needsInput)", systemImage: "hand.raised.fill")
                    .foregroundStyle(.orange)
            }
            if project.running > 0 {
                Label("\(project.running)", systemImage: "bolt.horizontal.fill")
                    .foregroundStyle(Color.accentColor)
            }
            if project.unread > 0 {
                Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                    .accessibilityLabel("\(project.unread) 未读")
            }
        }
        .font(.caption.weight(.semibold))
        .labelStyle(CompactCueLabel())
        .monospacedDigit()
    }
}

private struct CompactCueLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// The compact strip under the title (the desktop's project rail, laid across): 全部, then every
/// project. One tap switches the list under it; the strip scrolls sideways and keeps the current
/// project in view.
struct ProjectStrip: View, Equatable {
    let chips: [ListProjectChip]
    /// The same AppStorage location for the lifetime of the strip, including when equality skips a render.
    @Binding var selection: String

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.chips == rhs.chips }

    private struct Position: Equatable {
        let id: String
        let index: Int
    }

    var body: some View {
        let index = chips.firstIndex(where: \.isSelected) ?? 0
        let position = Position(id: chips[index].id, index: index)
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(chips) { chip($0) }
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("project-strip")
            .onChange(of: position, initial: true) { old, current in
                if old.id == current.id {
                    proxy.scrollTo(current.id, anchor: .center)
                } else {
                    withAnimation(.snappy) { proxy.scrollTo(current.id, anchor: .center) }
                }
            }
        }
    }

    private func chip(_ chip: ListProjectChip) -> some View {
        let tint = chip.id.isEmpty ? Color.accentColor : ProjectColor.color(for: chip.projectKey)
        return Button {
            guard !chip.isSelected, chip.id != selection else { return }
            Haptics.play(.light)
            withAnimation(.snappy) { selection = chip.id }
        } label: {
            HStack(spacing: 5) {
                if !chip.id.isEmpty {
                    Circle().fill(tint).frame(width: 7, height: 7)
                }
                Text(chip.name).lineLimit(1)
                if chip.attention != .none {
                    Circle().fill(chip.attention == .needsInput ? Color.orange : Color.accentColor)
                        .frame(width: 6, height: 6)
                }
            }
            .font(.subheadline.weight(chip.isSelected ? .semibold : .regular))
            .foregroundStyle(chip.isSelected ? .primary : .secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: 200)
            .background(chip.isSelected ? tint.opacity(0.24) : Color(.secondarySystemBackground), in: .capsule)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chip.isSelected ? .isSelected : [])
        .accessibilityValue(attentionText(chip.attention))
    }

    private func attentionText(_ attention: ListProjectChip.Attention) -> String {
        switch attention {
        case .none: ""
        case .running: "运行中"
        case .unread: "未读"
        case .needsInput: "需要处理"
        }
    }
}

/// The phone's counterpart of the desktop rail (Monocode's WorkspaceDrawer): 全部, then the projects
/// with their latest activity, pinned first. Picking one switches the list under it as the sheet
/// shuts. Search narrows by name.
struct ProjectDrawer: View {
    let projects: [ProjectSummary]
    let total: Int
    let scope: String?
    /// Host names when several are shown, so a project says which host it is on.
    let hostNames: [UUID: String]
    let hostFilter: UUID?
    let select: (String?) -> Void
    @Environment(Router.self) private var router
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let shown = shown
        let pinned = shown.filter(\.isPinned)
        let rest = shown.filter { !$0.isPinned }
        TimelineView(.everyMinute) { context in
            List {
                if needle.isEmpty {
                    Section {
                        row(selected: scope == nil, action: { pick(nil) }) {
                            Image(systemName: "square.stack.3d.up.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(Color.secondary.gradient, in: .rect(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("全部").font(.body.weight(.semibold))
                                Text("\(projects.count) 个项目 · \(total) 个会话")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        NavigationLink {
                            AgentFolderBrowser(host: hostFilter) { dismiss() }
                        } label: {
                            Label("会话文件夹", systemImage: "folder.fill")
                        }
                    }
                }
                if !pinned.isEmpty {
                    Section("置顶") { ForEach(pinned) { projectRow($0, now: context.date) } }
                }
                if !rest.isEmpty {
                    Section("项目") { ForEach(rest) { projectRow($0, now: context.date) } }
                }
            }
            .listStyle(.insetGrouped)
            .overlay {
                if shown.isEmpty && !needle.isEmpty {
                    ContentUnavailableView.search(text: needle)
                } else if projects.isEmpty {
                    ContentUnavailableView("还没有项目", systemImage: "folder", description: Text("新建对话后，项目会出现在这里。"))
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索项目")
        .navigationTitle("项目")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(role: .close) { dismiss() }
            }
        }
    }

    private var needle: String { query.trimmingCharacters(in: .whitespaces) }

    private var shown: [ProjectSummary] {
        needle.isEmpty ? projects : projects.filter { $0.name.localizedStandardContains(needle) }
    }

    private func pick(_ id: String?) {
        if id != scope { Haptics.play(.light) }
        select(id)
        dismiss()
    }

    private func projectRow(_ project: ProjectSummary, now: Date) -> some View {
        row(selected: scope == project.id, action: { pick(project.id) }) {
            ProjectBadge(project: project)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(detail(project, now: now))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            ProjectCues(project: project)
        }
        .contextMenu {
            if let host = project.hostID {
                Button("在此项目新建对话", systemImage: "square.and.pencil") {
                    dismiss()
                    router.newConversation = .init(hostID: host, projectKey: project.projectKey)
                }
                Button("在此设备隐藏此项目", systemImage: "eye.slash") {
                    store.setHidden(true, projectKey: project.projectKey, name: project.name, on: host)
                    Haptics.play(.light)
                }
            }
        }
    }

    /// "12 个会话 · 5分 · Mac mini": its rows, when it was last active, and its host when several show.
    private func detail(_ project: ProjectSummary, now: Date) -> String {
        var parts = ["\(project.count) 个会话"]
        if project.latest > 0 {
            parts.append(RelativeTime.chat(Date(timeIntervalSince1970: project.latest / 1000), now: now))
        }
        if hostNames.count > 1, let host = project.hostID.flatMap({ hostNames[$0] }) { parts.append(host) }
        return parts.joined(separator: " · ")
    }

    private func row(selected: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                content()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
