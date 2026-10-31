import PaseoCore
import SwiftUI

/// 设置 › 主机 › one host: its routes (局域网 / 中继) with the live one marked, adding a route by
/// pasting an address or pairing link, removing one, and trying them all.
struct HostDetailView: View {
    let hostID: UUID
    @Environment(AppStore.self) private var store
    @State private var input = ""
    @State private var isAdding = false
    @State private var isProbing = false
    @State private var failure: String?
    @State private var confirmation: String?
    @State private var routeToRemove: HostRoute?

    var body: some View {
        Form {
            if let host {
                routesSection(host)
                addSection(host)
                hostSection(host)
            }
        }
        .navigationTitle(host?.name ?? "主机")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("删除线路", isPresented: Binding(get: { routeToRemove != nil }, set: { if !$0 { routeToRemove = nil } }),
                            titleVisibility: .visible, presenting: routeToRemove) { route in
            Button("删除\(route.title)线路", role: .destructive) { store.removeRoute(route.id, from: hostID) }
        } message: { _ in
            Text("它的地址会从钥匙串中删除。")
        }
        .onChange(of: input) {
            failure = nil
            confirmation = nil
        }
    }

    private var host: HostConfig? { store.hosts.first { $0.id == hostID } }
    private var session: HostSession? { store.sessions[hostID] }

    // MARK: Routes

    private func routesSection(_ host: HostConfig) -> some View {
        Section {
            ForEach(RoutePlan.ordered(host.routes)) { route in
                routeRow(route)
                    .swipeActions {
                        if host.routes.count > 1 {
                            Button("删除", systemImage: "trash", role: .destructive) { routeToRemove = route }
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
                        Label("测试线路", systemImage: "arrow.triangle.2.circlepath")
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
            Text(host.routes.count > 1
                 ? "连接时同时尝试所有线路，局域网优先。离开局域网时自动改走中继，回到局域网后再切回来，打开的会话不受影响。"
                 : "可以再添加一条线路：在家用局域网地址，外出时用 `paseo daemon pair` 生成的配对链接走中继。")
        }
    }

    private func routeRow(_ route: HostRoute) -> some View {
        let isActive = session?.activeRouteID == route.id && session?.connection == .connected
        return HStack(spacing: 12) {
            Image(systemName: route.kind == .pairing ? "network.badge.shield.half.filled" : "wifi")
                .foregroundStyle(isActive ? Color.accentColor : .secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(route.title)
                    if isActive {
                        Text("当前").font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor)
                    }
                }
                Text(route.kind == .pairing ? "端到端加密" : "直连")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            status(for: route, isActive: isActive)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func status(for route: HostRoute, isActive: Bool) -> some View {
        if isActive {
            Text(session?.latencyMs.map { "\($0) ms" } ?? "已连接")
                .monospacedDigit()
        } else {
            switch session?.routeStatus[route.id] {
            case .connecting?:
                ProgressView()
            case .reachable(let ms)?:
                Text(ms.map { "可用 · 连接 \($0) ms" } ?? "可用")
                    .monospacedDigit()
            case .unreachable(let reason)?:
                Text("不可用").help(reason)
            case nil:
                Text(host?.isEnabled == false ? "已停用" : "—")
            }
        }
    }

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
                confirmation = "已添加\(route.title)线路"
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
