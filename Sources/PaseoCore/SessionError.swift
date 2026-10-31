// Adapted from monocode/mobile/src/features/sessions/sessionError.ts (MIT, Copyright (c) 2026 Nick).
import Foundation

/// What a failed turn's error text means, in Chinese copy. Monocode only rewrites one desktop-specific
/// error; usage limits and sign-in problems are recognised here from the providers' own wording.
public struct SessionErrorInfo: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A plan or rate limit; `resetAt` is when it lifts, if the text says.
        case usageLimit
        /// The account is signed out, removed or rejected.
        case auth
        case generic
    }

    public var kind: Kind
    public var title: String
    /// A short explanation in Chinese; for generic errors, the error text itself.
    public var message: String
    /// The original text, for the sheet's details and copy.
    public var details: String
    /// What to do next, when there is something to do.
    public var recovery: String?
    public var resetAt: Date?

    /// "将于 19:00 重置 · 还有 2小时27分" (or "额度应已重置" once the time has passed).
    public func resetLine(now: Date = .now, calendar: Calendar = .current) -> String? {
        guard let resetAt else { return nil }
        let remaining = resetAt.timeIntervalSince(now)
        if remaining <= 0 { return "额度应已重置" }
        return "将于 \(SessionError.clock(resetAt, now: now, calendar: calendar)) 重置 · 还有 \(SessionError.remaining(remaining))"
    }
}

public enum SessionError {
    /// Classifies an agent's error text. Clock times without a zone are read in `calendar`'s time zone.
    public static func classify(_ text: String, now: Date = .now, calendar: Calendar = .current) -> SessionErrorInfo {
        let details = text.trimmingCharacters(in: .whitespacesAndNewlines)

        if details.contains(#/\bremoved provider account\b/#.ignoresCase()) {
            // Monocode's wording for an account removed on the desktop.
            return SessionErrorInfo(
                kind: .auth, title: "账号不可用", message: "此会话使用的账号已被移除。", details: details,
                recovery: "请在电脑上为 Paseo 选择其他账号，或新建一个对话。")
        }
        if isUsageLimit(details) {
            let resetAt = resetDate(in: details, now: now, calendar: calendar)
            return SessionErrorInfo(
                kind: .usageLimit, title: "已达使用上限", message: "对话已保存，额度恢复后可以继续。", details: details,
                recovery: nil, resetAt: resetAt)
        }
        if isAuth(details) {
            return SessionErrorInfo(
                kind: .auth, title: "需要重新登录", message: "提供方拒绝了请求，账号可能已登出或密钥无效。", details: details,
                recovery: "请在运行 Paseo 的电脑上重新登录该提供方，然后回到这里继续。")
        }
        return SessionErrorInfo(kind: .generic, title: "无法继续", message: details.isEmpty ? "智能体遇到了错误。" : details, details: details)
    }

    // MARK: - Kinds

    private static func isUsageLimit(_ text: String) -> Bool {
        text.contains(#/usage limit|limit reached|hit your (?:\w+ )?limit|\d+-hour limit|weekly limit|rate.?limit|too many requests|quota (?:exceeded|exhausted)|exceeded your (?:current )?quota|insufficient[_ ]quota|usageLimitExceeded|credit balance is too low|\b429\b/#.ignoresCase())
    }

    private static func isAuth(_ text: String) -> Bool {
        text.contains(#/not logged in|please (?:run )?\/?login|log ?in again|sign in again|authentication[_ ](?:error|failed|required)|invalid (?:api[ _-]?key|x-api-key|token|credentials)|unauthori[sz]ed|\b401\b|token (?:has )?expired|oauth token/#.ignoresCase())
    }

    // MARK: - Reset time

    /// When a limit lifts, from the shapes the CLIs print:
    /// "usage limit reached|1760000000", "try again in 2 hours 27 minutes", "resets 7pm (Asia/Shanghai)",
    /// "try again at 7:00 PM", "resets Oct 31, 7am", or an ISO date.
    static func resetDate(in text: String, now: Date, calendar: Calendar) -> Date? {
        // 1. Unix time after a pipe or "resetsAt": seconds or milliseconds.
        if let match = text.firstMatch(of: #/(?:\||resets?_?at["':=\s]+)(\d{10}|\d{13})\b/#.ignoresCase()),
           let value = Double(match.1) {
            let seconds = match.1.count == 13 ? value / 1000 : value
            return Date(timeIntervalSince1970: seconds)
        }
        // 2. ISO 8601.
        if let match = text.firstMatch(of: #/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?::\d{2}(?:\.\d+)?)?(?:Z|[+-]\d{2}:?\d{2})/#),
           let date = iso(String(match.0)) {
            return date
        }
        // 3. Relative: "in 2 hours 27 minutes", "in 38m".
        if let match = text.firstMatch(of: #/\b(?:in|after)\s+((?:\d+(?:\.\d+)?\s*(?:days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b[\s,]*(?:and\s+)?)+)/#.ignoresCase()) {
            let seconds = duration(String(match.1))
            if seconds > 0 { return now.addingTimeInterval(seconds) }
        }
        // 4. Clock time, optionally with a date and a zone: "resets Oct 31, 7pm (Asia/Shanghai)".
        return clockDate(in: text, now: now, calendar: calendar)
    }

    private static func iso(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return plain.date(from: text) ?? fractional.date(from: text)
    }

    /// "2 hours 27 minutes" → seconds.
    static func duration(_ text: String) -> TimeInterval {
        var total = 0.0
        for match in text.matches(of: #/(\d+(?:\.\d+)?)\s*(days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b/#.ignoresCase()) {
            guard let value = Double(match.1) else { continue }
            switch match.2.lowercased().first {
            case "d": total += value * 86_400
            case "h": total += value * 3600
            case "m": total += value * 60
            default: total += value
            }
        }
        return total
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    private static func clockDate(in text: String, now: Date, calendar: Calendar) -> Date? {
        let pattern = #/\b(?:resets?|try again|available again|until|at)\s*(?:at|on|in|after)?\s*(?:(?:(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,|\s+at)?\s*)?)(\d{1,2})(?::(\d{2}))?\s*(am|pm)?(?:\s*\(([A-Za-z_]+\/[A-Za-z_\/+-]+|UTC|GMT)\))?/#.ignoresCase()
        guard let match = text.firstMatch(of: pattern),
              var hour = Int(match.3) else { return nil }
        let minute = match.4.flatMap { Int($0) } ?? 0
        let meridiem = match.5.map { $0.lowercased() }
        // A bare number is not a time ("resets in 3 …" is handled above); require am/pm or minutes.
        if meridiem == nil, match.4 == nil { return nil }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (meridiem == "pm" ? 12 : 0)
        }
        guard hour < 24, minute < 60 else { return nil }

        var calendar = calendar
        if let zone = match.6, let timeZone = TimeZone(identifier: String(zone)) {
            calendar.timeZone = timeZone
        }

        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        if let monthName = match.1, let month = months.firstIndex(of: monthName.lowercased().prefix(3).description), let day = match.2.flatMap({ Int($0) }) {
            parts.month = month + 1
            parts.day = day
            guard var date = calendar.date(from: parts) else { return nil }
            // A date already past this year means next year.
            if date <= now, let next = calendar.date(byAdding: .year, value: 1, to: date) { date = next }
            return date
        }
        guard var date = calendar.date(from: parts) else { return nil }
        // A time already past today means tomorrow.
        if date <= now, let next = calendar.date(byAdding: .day, value: 1, to: date) { date = next }
        return date
    }

    // MARK: - Formatting

    /// "2小时27分", "38分", "不到 1 分".
    static func remaining(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "不到 1 分" }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return "\(minutes)分" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours)小时" : "\(hours)小时\(minutes % 60)分" }
        let days = hours / 24
        return hours % 24 == 0 ? "\(days)天" : "\(days)天\(hours % 24)小时"
    }

    /// "19:00" today, "10月31日 19:00" otherwise.
    static func clock(_ date: Date, now: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "H:mm" : "M月d日 H:mm"
        return formatter.string(from: date)
    }
}
