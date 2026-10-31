import PaseoCore
import SwiftUI

/// Conversations and projects hidden on this device, with a way to show them again.
struct HiddenItemsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        // Each host keeps its own device-only list; with several, each gets its own sections.
        let sessions = store.enabledSessions.filter { !$0.local.hiddenAgents.isEmpty || !$0.local.hiddenProjects.isEmpty }
        let named = store.enabledSessions.count > 1
        Group {
            if sessions.isEmpty {
                ContentUnavailableView("没有隐藏的内容", systemImage: "eye", description: Text("在会话列表中左滑或长按即可隐藏会话或项目。"))
            } else {
                Form {
                    ForEach(sessions, id: \.id) { session in
                        let prefix = named ? "\(session.host.name) · " : ""
                        let agents = sorted(session.local.hiddenAgents)
                        let projects = sorted(session.local.hiddenProjects)
                        if !agents.isEmpty {
                            Section(prefix + "会话") {
                                ForEach(agents, id: \.key) { id, title in
                                    row(title, note: session.agents[id] == nil ? "已不在列表中" : nil) {
                                        store.unhideAgent(id, on: session.id)
                                    }
                                }
                            }
                        }
                        if !projects.isEmpty {
                            Section(prefix + "项目") {
                                ForEach(projects, id: \.key) { key, name in
                                    row(name, note: nil) {
                                        store.setHidden(false, projectKey: key, name: name, on: session.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("已隐藏")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String, note: String?, show: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2)
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("显示") {
                show()
                Haptics.play(.light)
            }
            .buttonStyle(.borderless)
        }
    }

    private func sorted(_ items: [String: String]) -> [(key: String, value: String)] {
        items.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
    }
}
