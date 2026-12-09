import Foundation

// Provider quota usage (Claude, Codex, Cursor…), as the daemon reports it: the SDK's
// `listUsageReports`, which reads `UsageReportEntry` from `@getpaseo/protocol/messages` (and the
// older `provider.usage.list` on daemons from before `usageSources`). Read only.

/// One provider account's report: its quota windows (5 hours, weekly…), balances and details.
public struct UsageReport: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable { case available, unavailable, error }

    public var id: String
    public var sourceId: String
    public var sourceLabel: String
    /// The account as the provider names it (may be an e-mail; shown only in the app).
    public var accountLabel: String?
    public var fetchedAt: Date?
    public var status: Status
    public var planLabel: String?
    public var windows: [UsageWindow]
    public var balances: [UsageBalance]
    public var details: [UsageDetail]
    /// Why there is no data (status unavailable / error), in words.
    public var problem: String?

    public init(id: String, sourceId: String, sourceLabel: String, accountLabel: String? = nil, fetchedAt: Date? = nil,
                status: Status, planLabel: String? = nil, windows: [UsageWindow] = [], balances: [UsageBalance] = [],
                details: [UsageDetail] = [], problem: String? = nil) {
        self.id = id
        self.sourceId = sourceId
        self.sourceLabel = sourceLabel
        self.accountLabel = accountLabel
        self.fetchedAt = fetchedAt
        self.status = status
        self.planLabel = planLabel
        self.windows = windows
        self.balances = balances
        self.details = details
        self.problem = problem
    }

    /// The windows a summary shows (the provider's `summary` ones, else all of them).
    public var summaryWindows: [UsageWindow] {
        let marked = windows.filter { $0.summary == true }
        return marked.isEmpty ? windows : marked
    }

    /// The most used of the summary windows: the one that runs out first.
    public var tightestWindow: UsageWindow? {
        summaryWindows.filter { $0.usedFraction != nil }.max { $0.usedFraction! < $1.usedFraction! }
    }
}

/// A quota window. Percentages are 0…100 as the daemon sends them.
public struct UsageWindow: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var shortLabel: String?
    public var summary: Bool?
    public var usedPct: Double?
    public var remainingPct: Double?
    public var resetsAt: Date?
    public var tone: String?

    public init(id: String, label: String, shortLabel: String? = nil, summary: Bool? = nil, usedPct: Double? = nil,
                remainingPct: Double? = nil, resetsAt: Date? = nil, tone: String? = nil) {
        self.id = id
        self.label = label
        self.shortLabel = shortLabel
        self.summary = summary
        self.usedPct = usedPct
        self.remainingPct = remainingPct
        self.resetsAt = resetsAt
        self.tone = tone
    }

    /// Used share 0…1: `usedPct`, else what `remainingPct` leaves; nil when neither is known.
    public var usedFraction: Double? {
        let pct = usedPct ?? remainingPct.map { 100 - $0 }
        return pct.map { min(max($0 / 100, 0), 1) }
    }

    /// The label in Chinese for the common windows; others as the provider names them.
    public var displayLabel: String {
        switch id {
        case "five_hour": "5 小时"
        case "weekly": "每周"
        case "monthly": "每月"
        case "daily": "每天"
        default:
            switch label.lowercased() {
            case "5 hours": "5 小时"
            case "weekly": "每周"
            case "monthly": "每月"
            case "daily": "每天"
            case "total": "总计"
            default: label
            }
        }
    }

    /// The shortest label (the widget's): "5h", "周"…
    public var compactLabel: String {
        switch id {
        case "five_hour": "5h"
        case "weekly": "周"
        case "monthly": "月"
        case "daily": "天"
        default: shortLabel ?? displayLabel
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, shortLabel, summary, usedPct, remainingPct, resetsAt, tone
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
        shortLabel = try c.decodeIfPresent(String.self, forKey: .shortLabel)
        summary = try c.decodeIfPresent(Bool.self, forKey: .summary)
        usedPct = try c.decodeIfPresent(Double.self, forKey: .usedPct)
        remainingPct = try c.decodeIfPresent(Double.self, forKey: .remainingPct)
        resetsAt = try UsageDate.decode(c, .resetsAt)
        tone = try c.decodeIfPresent(String.self, forKey: .tone)
    }
}

public struct UsageBalance: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var used: Double?
    public var remaining: Double?
    public var limit: Double?
    /// tokens, usd, credits or requests.
    public var unit: String
    public var resetsAt: Date?

    public init(id: String, label: String, used: Double? = nil, remaining: Double? = nil, limit: Double? = nil,
                unit: String, resetsAt: Date? = nil) {
        self.id = id
        self.label = label
        self.used = used
        self.remaining = remaining
        self.limit = limit
        self.unit = unit
        self.resetsAt = resetsAt
    }

    private enum CodingKeys: String, CodingKey { case id, label, used, remaining, limit, unit, resetsAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? id
        used = try c.decodeIfPresent(Double.self, forKey: .used)
        remaining = try c.decodeIfPresent(Double.self, forKey: .remaining)
        limit = try c.decodeIfPresent(Double.self, forKey: .limit)
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        resetsAt = try UsageDate.decode(c, .resetsAt)
    }

    private static let locale = Locale(identifier: "zh_CN")

    /// "剩余 40,872 点数", "已用 $12.50 / $100"…
    public var text: String {
        func amount(_ value: Double) -> String {
            switch unit {
            // The interface is Chinese only; a fixed locale keeps the grouping the same everywhere.
            case "usd": "$" + value.formatted(.number.precision(.fractionLength(2)).locale(Self.locale))
            default: value.formatted(.number.precision(.fractionLength(0)).locale(Self.locale))
            }
        }
        let unitText = switch unit {
        case "tokens": " tokens"
        case "credits": " 点数"
        case "requests": " 次"
        default: ""
        }
        if let used, let limit { return "已用 \(amount(used)) / \(amount(limit))\(unitText)" }
        if let remaining { return "剩余 \(amount(remaining))\(unitText)" }
        if let used { return "已用 \(amount(used))\(unitText)" }
        return "—"
    }
}

public struct UsageDetail: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var value: String

    public init(id: String, label: String, value: String) {
        self.id = id
        self.label = label
        self.value = value
    }
}

extension UsageReport {
    private enum CodingKeys: String, CodingKey {
        case id, sourceId, sourceLabel, account, fetchedAt, report
        // The flattened form this type encodes to (the disk cache).
        case accountLabel, status, planLabel, windows, balances, details, problem
    }

    private enum AccountKeys: String, CodingKey { case label }
    private enum ReportKeys: String, CodingKey { case status, planLabel, windows, balances, details, problem, error }
    private enum ProblemKeys: String, CodingKey { case kind, status, detail }

    /// Reads the daemon's `UsageReportEntry` (`report` nested), or this type's own encoding.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sourceId = try c.decodeIfPresent(String.self, forKey: .sourceId) ?? id
        sourceLabel = try c.decodeIfPresent(String.self, forKey: .sourceLabel) ?? sourceId
        fetchedAt = try UsageDate.decode(c, .fetchedAt)
        guard c.contains(.report) else {
            accountLabel = try c.decodeIfPresent(String.self, forKey: .accountLabel)
            status = try c.decode(Status.self, forKey: .status)
            planLabel = try c.decodeIfPresent(String.self, forKey: .planLabel)
            windows = try c.decodeIfPresent([UsageWindow].self, forKey: .windows) ?? []
            balances = try c.decodeIfPresent([UsageBalance].self, forKey: .balances) ?? []
            details = try c.decodeIfPresent([UsageDetail].self, forKey: .details) ?? []
            problem = try c.decodeIfPresent(String.self, forKey: .problem)
            return
        }
        if c.contains(.account) {
            let account = try c.nestedContainer(keyedBy: AccountKeys.self, forKey: .account)
            accountLabel = try account.decodeIfPresent(String.self, forKey: .label).flatMap { $0.isEmpty ? nil : $0 }
        } else {
            accountLabel = nil
        }
        let r = try c.nestedContainer(keyedBy: ReportKeys.self, forKey: .report)
        // An unknown status from a newer daemon reads as an error, with no data.
        status = Status(rawValue: try r.decode(String.self, forKey: .status)) ?? .error
        planLabel = try r.decodeIfPresent(String.self, forKey: .planLabel).flatMap { $0.isEmpty ? nil : $0 }
        windows = try r.decodeIfPresent([UsageWindow].self, forKey: .windows) ?? []
        balances = try r.decodeIfPresent([UsageBalance].self, forKey: .balances) ?? []
        details = try r.decodeIfPresent([UsageDetail].self, forKey: .details) ?? []
        switch status {
        case .available:
            problem = nil
        case .error:
            problem = try r.decodeIfPresent(String.self, forKey: .error) ?? "读取失败"
        case .unavailable:
            if r.contains(.problem) {
                let p = try r.nestedContainer(keyedBy: ProblemKeys.self, forKey: .problem)
                problem = switch try p.decodeIfPresent(String.self, forKey: .kind) {
                case "expired": "登录已过期"
                case "rejected": "被服务商拒绝（HTTP \(try p.decodeIfPresent(Int.self, forKey: .status) ?? 0)）"
                case "no_quota":
                    try p.decodeIfPresent(String.self, forKey: .detail).flatMap { $0.isEmpty ? nil : $0 } ?? "没有额度信息"
                default: "暂不可用"
                }
            } else {
                problem = "暂不可用"
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(sourceId, forKey: .sourceId)
        try c.encode(sourceLabel, forKey: .sourceLabel)
        try c.encodeIfPresent(accountLabel, forKey: .accountLabel)
        try c.encodeIfPresent(fetchedAt.map(UsageDate.string), forKey: .fetchedAt)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(planLabel, forKey: .planLabel)
        try c.encode(windows, forKey: .windows)
        try c.encode(balances, forKey: .balances)
        try c.encode(details, forKey: .details)
        try c.encodeIfPresent(problem, forKey: .problem)
    }
}

extension UsageWindow {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(shortLabel, forKey: .shortLabel)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(usedPct, forKey: .usedPct)
        try c.encodeIfPresent(remainingPct, forKey: .remainingPct)
        try c.encodeIfPresent(resetsAt.map(UsageDate.string), forKey: .resetsAt)
        try c.encodeIfPresent(tone, forKey: .tone)
    }
}

extension UsageBalance {
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(used, forKey: .used)
        try c.encodeIfPresent(remaining, forKey: .remaining)
        try c.encodeIfPresent(limit, forKey: .limit)
        try c.encode(unit, forKey: .unit)
        try c.encodeIfPresent(resetsAt.map(UsageDate.string), forKey: .resetsAt)
    }
}

/// A host's usage as last read: what the page shows, and what the disk cache keeps for offline.
public struct HostUsage: Codable, Equatable, Sendable {
    /// False when the daemon is too old to report usage.
    public var supported: Bool
    public var reports: [UsageReport]
    /// When the app read it.
    public var readAt: Date

    public init(supported: Bool, reports: [UsageReport], readAt: Date = .now) {
        self.supported = supported
        self.reports = reports
        self.readAt = readAt
    }

    /// Accounts with data first (in the daemon's order), then those without.
    public var sorted: [UsageReport] {
        reports.filter { $0.status == .available } + reports.filter { $0.status != .available }
    }

    /// Up to `limit` providers for the widget: each with its tightest window, most used first.
    public func meters(limit: Int = 3) -> [(report: UsageReport, window: UsageWindow)] {
        let rows = reports.compactMap { report in
            report.status == .available ? report.tightestWindow.map { (report: report, window: $0) } : nil
        }
        return Array(rows.enumerated()
            .sorted { a, b in
                let fa = a.element.window.usedFraction ?? 0, fb = b.element.window.usedFraction ?? 0
                return fa != fb ? fa > fb : a.offset < b.offset
            }
            .map(\.element)
            .prefix(limit))
    }
}

/// When a window resets, in words: "2 小时 15 分后重置", "3 天后重置".
public enum UsageResetText {
    public static func string(_ date: Date?, now: Date = .now) -> String? {
        guard let date else { return nil }
        let left = date.timeIntervalSince(now)
        if left <= 60 { return "即将重置" }
        let minutes = Int(left / 60)
        if minutes < 60 { return "\(minutes) 分钟后重置" }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? "\(hours) 小时后重置" : "\(hours) 小时 \(rest) 分后重置"
        }
        let days = hours / 24
        let restHours = hours % 24
        return restHours == 0 || days >= 3 ? "\(days) 天后重置" : "\(days) 天 \(restHours) 小时后重置"
    }
}

/// ISO 8601 with or without fractional seconds, as the daemon writes dates.
enum UsageDate {
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()
    private static let lock = NSLock()

    static func parse(_ text: String) -> Date? {
        lock.withLock { fractional.date(from: text) ?? plain.date(from: text) }
    }

    static func string(_ date: Date) -> String {
        lock.withLock { fractional.string(from: date) }
    }

    /// A date field that may be missing, null or unreadable (then nil rather than a failed decode).
    static func decode<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) throws -> Date? {
        try c.decodeIfPresent(String.self, forKey: key).flatMap(parse)
    }
}
