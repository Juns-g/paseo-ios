// Adapted from monocode/mobile/src/features/workspace/relativeTime.ts and
// monocode/mobile/src/features/workspace/projectColors.ts (MIT, Copyright (c) 2026 Nick).
import Foundation

public enum RelativeTime {
    /// Compact age for one-line rows: "刚刚", "5分", "3时", "2天".
    public static func age(of date: Date, now: Date = .now) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 { return "刚刚" }
        if elapsed < 3600 { return "\(Int(elapsed / 60))分" }
        if elapsed < 86_400 { return "\(Int(elapsed / 3600))时" }
        return "\(Int(elapsed / 86_400))天"
    }

    /// Messages-style label for a conversation's last activity (see `CompactTime`).
    public static func chat(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        CompactTime.string(for: date, now: now, calendar: calendar)
    }
}

/// Stable per-project colour, from the desktop app's tab-group palette.
public enum ProjectColor {
    /// HSL triples (hue in degrees, saturation and lightness 0…1). The first is neutral.
    public static let palette: [(hue: Double, saturation: Double, lightness: Double)] = [
        (210, 0.08, 0.58), (211, 0.92, 0.62), (12, 0.80, 0.58), (45, 0.90, 0.55), (142, 0.55, 0.50),
        (330, 0.70, 0.62), (280, 0.55, 0.62), (175, 0.55, 0.48), (25, 0.85, 0.58),
    ]

    /// Index into `palette`; skips the neutral first entry like the desktop.
    public static func index(for project: String) -> Int {
        var hash: UInt32 = 0
        for unit in project.utf16 { hash = hash &* 31 &+ UInt32(unit) }
        return Int(hash % UInt32(palette.count - 1)) + 1
    }
}
