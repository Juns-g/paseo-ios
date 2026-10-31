import Foundation

/// Short Chinese timestamps for list rows, in the style of Messages:
/// 刚刚 · 7分钟前 · 14:05 · 昨天 · 周二 · 10月20日 · 2025/10/20.
public enum CompactTime {
    public static func string(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60))分钟前" }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .weekday], from: date)
        if calendar.isDate(date, inSameDayAs: now) { return String(format: "%02d:%02d", parts.hour!, parts.minute!) }
        if calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: -1, to: now)!) { return "昨天" }
        if let weekAgo = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)), date >= weekAgo {
            return weekdays[parts.weekday! - 1]
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) { return "\(parts.month!)月\(parts.day!)日" }
        return "\(parts.year!)/\(parts.month!)/\(parts.day!)"
    }

    /// "38秒", "4分12秒", "1小时5分".
    public static func duration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)秒" }
        if total < 3600 { return total % 60 == 0 ? "\(total / 60)分钟" : "\(total / 60)分\(total % 60)秒" }
        let minutes = (total % 3600) / 60
        return minutes == 0 ? "\(total / 3600)小时" : "\(total / 3600)小时\(minutes)分"
    }

    private static let weekdays = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
}
