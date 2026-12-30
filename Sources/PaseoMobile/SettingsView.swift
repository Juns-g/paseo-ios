import PaseoCore
import SwiftUI
import UIKit

struct SettingsView: View {
    /// False when pushed (the 更多 tab) rather than presented as a sheet.
    var showsDone = true
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Pref.theme) private var theme = ThemeChoice.system
    @AppStorage(Pref.conversationFontSize) private var fontSize = 17.0
    @AppStorage(Pref.expandWorkByDefault) private var expandWork = false
    @AppStorage(Pref.compactList) private var compactList = false
    @AppStorage(Pref.listGrouping) private var grouping = ListOptions.Grouping.live
    @AppStorage(Pref.listSort) private var sort = ListOptions.Sort.activity
    @AppStorage(Pref.sendBehavior) private var sendBehavior = SendBehavior.steer
    @AppStorage(Pref.autoReconnect) private var autoReconnect = true
    @AppStorage(Pref.haptics) private var haptics = true
    @State private var showsConnect = false
    @State private var hostToRemove: HostConfig?
    @State private var isMeasuring = false
    @State private var cacheBytes: Int?
    @State private var confirmsClearCache = false
    @State private var didCopy = false

    var body: some View {
        Form {
            hostsSection
            CloudSyncSection()
            if store.activeHost != nil { connectionSection }
            appearanceSection
            listSection
            behaviorSection
            NotificationSection()
            cacheSection
            diagnosticsSection
            aboutSection
        }
        .navigationTitle("设置")
        .toolbar {
            if showsDone {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showsConnect) {
            NavigationStack { ConnectView(isOnboarding: false) }
                .presentationSizing(.form)
        }
        .confirmationDialog(
            "删除主机", isPresented: Binding(get: { hostToRemove != nil }, set: { if !$0 { hostToRemove = nil } }),
            titleVisibility: .visible, presenting: hostToRemove
        ) { host in
            Button("删除“\(host.name)”", role: .destructive) { store.removeHost(host.id) }
        } message: { _ in
            Text("会同时清除该主机的连接凭据、缓存和本机隐藏列表。")
        }
        .confirmationDialog("清除缓存", isPresented: $confirmsClearCache, titleVisibility: .visible) {
            Button("清除缓存", role: .destructive) {
                DiskCache.clearAll()
                Task { await refreshCacheSize() }
            }
        } message: {
            Text("会话列表和消息会从守护进程重新加载。")
        }
        .task { await refreshCacheSize() }
        .task { await measureLatency() }
    }

    // MARK: - Sections

    private var hostsSection: some View {
        Section {
            ForEach(store.hosts) { host in
                HStack(spacing: 12) {
                    // Its routes, default and enable switch are on the detail page.
                    NavigationLink {
                        HostDetailView(hostID: host.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(host.name).foregroundStyle(.primary)
                                    if host.id == store.activeHostID && store.hosts.count > 1 {
                                        Text("默认").font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor)
                                    }
                                }
                                Text(hostDetail(host))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if host.isEnabled {
                                Circle()
                                    .fill(statusColor(store.sessions[host.id]?.connection ?? .idle))
                                    .frame(width: 8, height: 8)
                                    .accessibilityLabel(connectionText(store.sessions[host.id]?.connection ?? .idle))
                            }
                        }
                        .contentShape(.rect)
                    }
                    Toggle("启用", isOn: Binding(get: { host.isEnabled }, set: { store.setEnabled($0, for: host.id) }))
                        .labelsHidden()
                        .disabled(host.isEnabled && store.enabledHosts.count == 1)
                }
                .swipeActions {
                    Button("删除", systemImage: "trash", role: .destructive) { hostToRemove = host }
                }
            }
            Button("添加主机", systemImage: "plus") { showsConnect = true }
        } header: {
            Text("主机")
        } footer: {
            Text(store.hosts.count > 1
                 ? "启用的主机同时保持连接，会话合并显示在一个列表里。点按主机查看它的线路、设为默认（新建对话从它开始，下方显示它的连接）。"
                 : "可以添加多台电脑的 Paseo；启用的主机会同时连接。点按主机查看它的线路（局域网 / 中继）。")
        }
    }

    /// "局域网 · 已连接", "中继 · 已连接 · 2 条线路", or the routes while not connected.
    private func hostDetail(_ host: HostConfig) -> String {
        let session = store.sessions[host.id]
        let routes = host.routes.count > 1 ? "\(host.routes.count) 条线路" : host.routes.first?.title ?? ""
        guard host.isEnabled else { return "\(routes) · 已停用" }
        if session?.connection == .connected, let route = session?.activeRoute {
            return [store.routeLabel(route).title, "已连接", host.routes.count > 1 ? routes : nil].compactMap { $0 }.joined(separator: " · ")
        }
        return "\(routes) · \(connectionText(session?.connection ?? .idle))"
    }

    private var connectionSection: some View {
        Section(store.hosts.count > 1 ? "默认主机：\(store.activeHost?.name ?? "")" : "当前连接") {
            LabeledContent("状态", value: connectionText(store.connection))
            if let route = store.activeSession?.activeRoute, store.connection == .connected {
                LabeledContent("线路", value: route.kind == .pairing ? "中继（端到端加密）" : "局域网直连")
            }
            LabeledContent("延迟") {
                HStack {
                    Text(store.latencyMs.map { "\($0) ms" } ?? "—")
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await measureLatency() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isMeasuring || store.connection != .connected)
                    .accessibilityLabel("重新测量延迟")
                }
            }
            LabeledContent("守护进程版本", value: store.server?.version ?? "—")
            LabeledContent("会话数", value: "\(store.activeSession?.agents.count ?? 0)")
            if let cold = store.coldStart {
                LabeledContent("冷启动", value: coldStartText(cold))
            }
            if case .disconnected = store.connection {
                Button("重新连接", systemImage: "arrow.triangle.2.circlepath") { store.reconnectIfNeeded() }
            }
        }
    }

    private var appearanceSection: some View {
        Section {
            Picker("主题", selection: $theme) {
                ForEach(ThemeChoice.allCases) { Text($0.title).tag($0) }
            }
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("对话字号", value: "\(Int(fontSize)) pt")
                Slider(value: $fontSize, in: 14...22, step: 1) {
                    Text("对话字号")
                } minimumValueLabel: {
                    Text("A").font(.footnote)
                } maximumValueLabel: {
                    Text("A").font(.title3)
                }
                Text("预览：你好，Paseo")
                    .font(.system(size: fontSize))
                    .foregroundStyle(.secondary)
            }
            Toggle("默认展开思考与工具调用", isOn: $expandWork)
            Toggle("紧凑列表", isOn: $compactList)
        } header: {
            Text("外观")
        } footer: {
            Text("紧凑列表：列表每行只显示标题和时间。")
        }
    }

    private var listSection: some View {
        Section {
            Picker("分组", selection: $grouping) {
                ForEach(ListOptions.Grouping.allCases) { Text($0.title).tag($0) }
            }
            Picker("排序", selection: $sort) {
                ForEach(ListOptions.Sort.allCases) { Text($0.title).tag($0) }
            }
            NavigationLink {
                HiddenItemsView()
            } label: {
                LabeledContent("已隐藏的会话与项目", value: "\(store.hiddenKeys.agents.count + store.hiddenKeys.projects.count)")
            }
        } header: {
            Text("会话列表")
        } footer: {
            Text("隐藏只在本设备生效，不会影响守护进程。")
        }
    }

    private var behaviorSection: some View {
        Section {
            Picker("运行中发送", selection: $sendBehavior) {
                ForEach(SendBehavior.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("自动重连", isOn: $autoReconnect)
            Toggle("触感反馈", isOn: $haptics)
        } header: {
            Text("行为")
        } footer: {
            Text("「引导」把消息插入当前回合。「中断」会先停止当前回合再发送。消息出现在「主机队列」后即可退出 App。主机会在当前回合结束后发送，队列暂停时需点「继续」。仅在本机排队时请保持 App 打开。长按发送按钮可临时切换方式。\n自动重连：回到前台时自动重新连接，并在断线后自动重试。")
        }
    }

    private var cacheSection: some View {
        Section {
            LabeledContent("缓存大小", value: cacheBytes.map { $0.formatted(.byteCount(style: .file)) } ?? "—")
            Button("清除缓存", role: .destructive) { confirmsClearCache = true }
        } header: {
            Text("缓存")
        } footer: {
            Text("缓存只用于启动时先显示会话列表和最近消息，清除后会从守护进程重新加载。")
        }
    }

    private var diagnosticsSection: some View {
        Section("诊断") {
            NavigationLink("连接日志") { DiagnosticsView() }
            Button {
                UIPasteboard.general.string = debugInfo
                Haptics.play(.light)
                didCopy = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    didCopy = false
                }
            } label: {
                Label(didCopy ? "已复制" : "复制调试信息", systemImage: didCopy ? "checkmark" : "doc.on.doc")
            }
        }
    }

    private var aboutSection: some View {
        Section("关于") {
            LabeledContent("版本", value: "\(store.appVersion) (\(Self.build))")
            LabeledContent("Paseo SDK", value: store.server?.sdkVersion ?? "—")
            Link("Paseo 官网", destination: URL(string: "https://paseo.sh")!)
            Link("文档", destination: URL(string: "https://paseo.sh/docs")!)
        }
    }

    // MARK: - State

    private func connectionText(_ connection: AppStore.Connection) -> String {
        switch connection {
        case .idle: "未连接"
        case .connecting: "连接中…"
        case .connected: "已连接"
        case .disconnected(let error): error.map { "已断开：\($0)" } ?? "已断开"
        }
    }

    private func statusColor(_ connection: AppStore.Connection) -> Color {
        switch connection {
        case .idle: .secondary
        case .connecting: .orange
        case .connected: .green
        case .disconnected: .red
        }
    }

    private func coldStartText(_ cold: ColdStart) -> String {
        let list = cold.firstListMs.map { "\($0) ms" } ?? "—"
        return "连接 \(cold.connectedMs) ms · 列表 \(list)"
    }

    private func measureLatency() async {
        isMeasuring = true
        await store.measureLatency()
        isMeasuring = false
    }

    private func refreshCacheSize() async {
        cacheBytes = await Task.detached { DiskCache.totalSize() }.value
    }

    // MARK: - Debug info

    private static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    /// Plain text for bug reports. Never includes host addresses, pairing links or error details,
    /// which can carry secrets.
    private var debugInfo: String {
        let state = switch store.connection {
        case .idle: "未连接"
        case .connecting: "连接中"
        case .connected: "已连接"
        case .disconnected: "已断开"
        }
        return [
            "Paseo iOS \(store.appVersion) (\(Self.build))",
            "Paseo SDK：\(store.server?.sdkVersion ?? "—")",
            "守护进程：\(store.server?.version ?? "—")",
            "传输：\(store.server.map { $0.transport == "relay" ? "中继" : "直连" } ?? "—")",
            "延迟：\(store.latencyMs.map { "\($0) ms" } ?? "—")",
            "连接状态：\(state)",
            "冷启动：\(store.coldStart.map(coldStartText) ?? "—")",
            "会话数：\(store.activeSession?.agents.count ?? 0)",
            "主机：\(store.enabledHosts.count) 台启用 / 共 \(store.hosts.count) 台",
            "iOS \(UIDevice.current.systemVersion)，\(Self.deviceModel)",
        ].joined(separator: "\n")
    }

    /// Hardware identifier such as `iPhone17,1`.
    private static var deviceModel: String {
        var system = utsname()
        uname(&system)
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
}
