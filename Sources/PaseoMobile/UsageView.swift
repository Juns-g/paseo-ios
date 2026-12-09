import PaseoCore
import PaseoLiveActivity
import SwiftUI
import UIKit
import WidgetKit

/// Each host's provider usage, kept through reloads and drops (`RetainedLoad`) and on disk for
/// offline launches. Also writes the home-screen widget's snapshot into the App Group: conversation
/// counts from every enabled host and the usage of the default host, whenever either changes.
@MainActor
@Observable
final class UsageCenter {
    static let shared = UsageCenter()

    /// Usage older than this is read again when the app comes to the front.
    static let staleAfter: TimeInterval = 5 * 60

    private(set) var loads: [UUID: RetainedLoad<HostUsage>] = [:]
    private(set) var refreshing: Set<UUID> = []
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    func start(store: AppStore) {
        guard self.store == nil else { return }
        self.store = store
        // Last launch's reads, so the page and the widget have something before any host answers.
        for host in store.hosts {
            if let usage = DiskCache(hostID: host.id).loadUsage() { loads[host.id] = RetainedLoad(usage) }
        }
        track()
        writeWidget()
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refreshWidgetUsageIfStale() } })
        observers.append(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.writeWidget() } })
    }

    /// A host's usage: the latest read (this launch's, else the disk cache's from the last one).
    func load(_ hostID: UUID) -> RetainedLoad<HostUsage> {
        loads[hostID] ?? RetainedLoad()
    }

    func refresh(_ session: HostSession, force: Bool = false) async {
        let id = session.id
        guard !refreshing.contains(id) else { return }
        refreshing.insert(id)
        defer { refreshing.remove(id) }
        var load = load(id)
        do {
            let usage = try await session.usageReports(force: force)
            load.succeed(usage)
            DiskCache(hostID: id).saveUsage(usage)
        } catch {
            load.fail(error.localizedDescription)
        }
        loads[id] = load
        if id == widgetSession?.id { scheduleWrite() }
    }

    // MARK: - Widget

    /// The host whose usage the widget shows: the default host, else the first enabled one.
    private var widgetSession: HostSession? {
        guard let store else { return nil }
        return store.activeSession ?? store.enabledSessions.first
    }

    /// Re-arms on every change of the conversations or the widget host's presence (Observation
    /// reports one change per registration).
    private func track() {
        guard let store else { return }
        withObservationTracking {
            _ = store.allAgents
            _ = widgetSession?.isOnline
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshWidgetUsageIfStale()
                self?.scheduleWrite()
                self?.track()
            }
        }
    }

    private func refreshWidgetUsageIfStale() {
        guard let session = widgetSession, session.isOnline else { return }
        if let readAt = load(session.id).value?.readAt, Date.now.timeIntervalSince(readAt) < Self.staleAfter { return }
        Task { await refresh(session) }
    }

    /// Coalesces bursts of list updates into one write.
    private func scheduleWrite() {
        writeTask?.cancel()
        writeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.writeWidget()
        }
    }

    private func writeWidget() {
        guard let store else { return }
        let usage = widgetSession.flatMap { load($0.id).value }
        let snapshot = WidgetSnapshot(agents: store.allAgents, usage: usage)
        if snapshot.save() { WidgetCenter.shared.reloadAllTimelines() }
    }
}

// MARK: - 更多 › 用量

/// The 更多 tab's row into the usage page, with the busiest window as its summary.
struct UsageEntrySection: View {
    let session: HostSession
    private var center: UsageCenter { .shared }

    var body: some View {
        Section {
            NavigationLink { UsageView(session: session) } label: {
                LabeledContent {
                    if let top = center.load(session.id).value?.meters(limit: 1).first,
                       let used = top.window.usedFraction {
                        Text("\(top.report.sourceLabel) \(Int((used * 100).rounded()))%").monospacedDigit()
                    }
                } label: {
                    Label("用量", systemImage: "gauge.with.dots.needle.33percent")
                }
            }
            .id("usage")
        }
    }
}

/// Each provider's quota windows on one host: used share, when it resets, when it was reported.
/// One column on iPhone, two on iPad. Offline, the last read stays shown.
struct UsageView: View {
    let session: HostSession
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var center: UsageCenter { .shared }

    var body: some View {
        let load = center.load(session.id)
        Group {
            switch load.display(isOffline: session.isOffline) {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .offline:
                ContentUnavailableView("主机未连接", systemImage: "wifi.slash", description: Text("连上后显示各服务的额度。"))
            case .failed(let message):
                ContentUnavailableView {
                    Label("无法读取用量", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("重试") { Task { await center.refresh(session, force: true) } }
                        .buttonStyle(.glassProminent)
                }
            case .loaded(let usage):
                if !usage.supported {
                    ContentUnavailableView("这台主机不提供用量", systemImage: "gauge.with.dots.needle.0percent",
                                           description: Text("需要较新的 Paseo 守护进程。"))
                } else if usage.reports.isEmpty {
                    ContentUnavailableView("没有用量来源", systemImage: "gauge.with.dots.needle.0percent",
                                           description: Text("主机上没有配置可读取额度的服务。"))
                } else {
                    cards(usage, staleError: load.staleError)
                }
            }
        }
        .navigationTitle("用量")
        .navigationSubtitle(session.host.name)
        .toolbarTitleDisplayMode(.inline)
        .task(id: session.isOnline) {
            if session.isOnline { await center.refresh(session) }
        }
    }

    private func cards(_ usage: HostUsage, staleError: String?) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
                            count: sizeClass == .regular ? 2 : 1)
        return ScrollView {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(usage.sorted) { UsageCard(report: $0, now: context.date) }
                    }
                    footer(usage, staleError: staleError, now: context.date)
                }
            }
            .padding()
            .frame(maxWidth: sizeClass == .regular ? 980 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .refreshable { await center.refresh(session, force: true) }
    }

    private func footer(_ usage: HostUsage, staleError: String?, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("读取于 \(Self.ago(usage.readAt, now: now))")
            if session.isOffline {
                Text("主机未连接，显示的是上次读取的数据。")
            } else if let staleError {
                Text("刷新失败：\(staleError)")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    static func ago(_ date: Date, now: Date) -> String {
        let age = RelativeTime.age(of: date, now: now)
        return age == "刚刚" ? age : "\(age)前"
    }
}

private struct UsageCard: View {
    let report: UsageReport
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if report.status == .available {
                ForEach(report.windows) { window in WindowMeter(window: window, now: now) }
                ForEach(report.balances) { balance in
                    LabeledContent(balance.label, value: balance.text)
                        .font(.subheadline)
                        .monospacedDigit()
                }
                ForEach(report.details) { detail in
                    LabeledContent(detail.label, value: detail.value)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if report.windows.isEmpty && report.balances.isEmpty && report.details.isEmpty {
                    Text("没有额度数据").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Label(report.problem ?? "暂不可用", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(report.status == .error ? .red : .orange)
            }
            if let fetchedAt = report.fetchedAt {
                Text("报告于 \(UsageView.ago(fetchedAt, now: now))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 20))
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(report.sourceLabel).font(.headline)
                if let account = report.accountLabel {
                    Text(account).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            if let plan = report.planLabel {
                Text(plan.capitalized)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.tint.opacity(0.15), in: .capsule)
            }
        }
    }
}

private struct WindowMeter: View {
    let window: UsageWindow
    let now: Date

    var body: some View {
        let used = window.usedFraction
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.displayLabel).font(.subheadline)
                Spacer()
                Text(used.map { "已用 \(Int(($0 * 100).rounded()))%" } ?? "—")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            ProgressView(value: used ?? 0)
                .tint(UsageTint.color(used: used, tone: window.tone))
            if let reset = UsageResetText.string(window.resetsAt, now: now) {
                Text(reset).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

enum UsageTint {
    /// Red past 90 %, orange past 75 % (or as the provider's tone says), else the accent.
    static func color(used: Double?, tone: String?) -> Color {
        let used = used ?? 0
        if tone == "danger" || used > 0.9 { return .red }
        if tone == "warning" || used > 0.75 { return .orange }
        return .accentColor
    }
}
