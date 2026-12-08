import PaseoCore
import SwiftUI

/// 设置 › 主机 › one host: its routes (`HostRoutesSection`), adding a route by pasting an address or
/// pairing link, and the host's own settings.
struct HostDetailView: View {
    let hostID: UUID
    @Environment(AppStore.self) private var store
    @State private var input = ""
    @State private var isAdding = false
    @State private var failure: String?
    @State private var confirmation: String?
    @State private var routeToRemove: HostRoute?

    var body: some View {
        Form {
            if let host {
                HostRoutesSection(hostID: host.id, onRemove: { routeToRemove = $0 })
                    .confirmationDialog("删除线路", isPresented: Binding(get: { routeToRemove != nil }, set: { if !$0 { routeToRemove = nil } }),
                                        titleVisibility: .visible, presenting: routeToRemove) { route in
                        Button("删除\(store.routeLabel(route).title)线路", role: .destructive) { store.removeRoute(route.id, from: hostID) }
                    } message: { _ in
                        Text("它的地址会从钥匙串中删除。")
                    }
                addSection(host)
                hostSection(host)
            }
        }
        .navigationTitle(host?.name ?? "主机")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: input) {
            failure = nil
            confirmation = nil
        }
    }

    private var host: HostConfig? { store.hosts.first { $0.id == hostID } }
    private var session: HostSession? { store.sessions[hostID] }

    // MARK: Add

    private func addSection(_ host: HostConfig) -> some View {
        Section {
            TextField("局域网地址或配对链接", text: $input, axis: .vertical)
                .lineLimit(1...3)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .submitLabel(.done)
                .onSubmit(add)
            PasteButton(payloadType: String.self) { strings in
                if let first = strings.first { input = first }
            }
            Button(action: add) {
                HStack {
                    Text("添加线路")
                    if isAdding {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAdding)
        } header: {
            Text("添加线路")
        } footer: {
            if let confirmation {
                Label(confirmation, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if let failure {
                Text(failure).foregroundStyle(.red)
            } else {
                Text("会先连接一次，确认它连到的是“\(host.name)”的守护进程。地址只保存在钥匙串中。")
            }
        }
    }

    private func add() {
        guard !isAdding else { return }
        isAdding = true
        failure = nil
        Task {
            defer { isAdding = false }
            do {
                let route = try await store.addRoute(input: input, to: hostID)
                input = ""
                confirmation = "已添加\(store.routeLabel(route).title)线路"
                Haptics.play(.success)
            } catch {
                failure = error.localizedDescription
                Haptics.play(.warning)
            }
        }
    }

    // MARK: Host

    private func hostSection(_ host: HostConfig) -> some View {
        Section("主机") {
            Toggle("启用", isOn: Binding(get: { host.isEnabled }, set: { store.setEnabled($0, for: hostID) }))
                .disabled(host.isEnabled && store.enabledHosts.count == 1)
            if store.hosts.count > 1 {
                if store.activeHostID == hostID {
                    LabeledContent("默认主机", value: "是")
                } else {
                    Button("设为默认主机") { store.select(hostID) }
                }
            }
            LabeledContent("守护进程版本", value: session?.server?.version ?? "—")
        }
    }
}

// MARK: - Routes

/// A host's routes (局域网 / Tailscale / 中继) with measured latency, a check on the live one, and the
/// choice between 自动 (race them all, LAN first) and one fixed route. Shared by 设置 › 主机 and 更多.
struct HostRoutesSection: View {
    let hostID: UUID
    /// Swipe to delete (设置 › 主机); the 更多 tab passes none.
    var onRemove: ((HostRoute) -> Void)? = nil
    @Environment(AppStore.self) private var store
    @State private var isProbing = false

    private var host: HostConfig? { store.hosts.first { $0.id == hostID } }
    private var session: HostSession? { store.sessions[hostID] }

    var body: some View {
        if let host {
            Section {
                ForEach(RoutePlan.ordered(host.routes)) { route in
                    row(route, host: host)
                        .swipeActions {
                            if let onRemove, host.routes.count > 1 {
                                Button("删除", systemImage: "trash", role: .destructive) { onRemove(route) }
                            }
                        }
                }
                if host.routes.count > 1 {
                    Picker("使用线路", selection: Binding(
                        get: { host.pinnedRouteID },
                        set: { store.setPinnedRoute($0, for: hostID) })) {
                        Text("自动").tag(UUID?.none)
                        ForEach(RoutePlan.ordered(host.routes)) { route in
                            Text("固定：\(store.routeLabel(route).title)").tag(Optional(route.id))
                        }
                    }
                }
                if host.isEnabled {
                    Button {
                        isProbing = true
                        Task {
                            await session?.probeRoutes()
                            isProbing = false
                        }
                    } label: {
                        HStack {
                            Label("测试延迟", systemImage: "arrow.triangle.2.circlepath")
                            if isProbing {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isProbing || session == nil)
                }
            } header: {
                Text("线路")
            } footer: {
                Text(footer(host))
            }
            .task(id: session?.connection == .connected) {
                // Latency of every route once per visit: the live one by ping, the others by a test connect.
                if session?.connection == .connected, host.routes.count > 1, session?.routeStatus.isEmpty == true {
                    await session?.probeRoutes()
                }
            }
        }
    }

    private func footer(_ host: HostConfig) -> String {
        if host.routes.count < 2 {
            return "可以再添加一条线路：在家用局域网或 Tailscale 地址，外出时用 `paseo daemon pair` 生成的配对链接走中继。"
        }
        if let pinned = host.pinnedRouteID, let route = host.routes.first(where: { $0.id == pinned }) {
            return "已固定走\(store.routeLabel(route).title)：断线后只重试这一条，不会自动切换。"
        }
        return "自动：同时尝试所有线路，局域网优先。离开局域网时改走其他线路，回来后再切回，打开的会话不受影响。"
    }

    private func row(_ route: HostRoute, host: HostConfig) -> some View {
        let label = store.routeLabel(route)
        let isActive = session?.activeRouteID == route.id && session?.connection == .connected
        return HStack(spacing: 12) {
            Image(systemName: label.systemImage)
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(label.title)
                    if host.pinnedRouteID == route.id {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text(label.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            status(for: route, isActive: isActive, host: host)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
            Image(systemName: "checkmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .opacity(isActive ? 1 : 0)
                .accessibilityHidden(!isActive)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    @ViewBuilder private func status(for route: HostRoute, isActive: Bool, host: HostConfig) -> some View {
        if isActive {
            Text(session?.latencyMs.map { "\($0) ms" } ?? "已连接")
                .monospacedDigit()
        } else {
            switch session?.routeStatus[route.id] {
            case .connecting?:
                ProgressView()
            case .reachable(let ms)?:
                Text(ms.map { "\($0) ms" } ?? "可用")
                    .monospacedDigit()
            case .unreachable(let reason)?:
                Text("不可用").help(reason)
            case nil:
                Text(host.isEnabled ? "—" : "已停用")
            }
        }
    }
}
