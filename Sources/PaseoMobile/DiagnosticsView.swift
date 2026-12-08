import PaseoCore
import SwiftUI

/// The in-memory connection log, newest first.
struct DiagnosticsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Group {
            if store.log.isEmpty {
                ContentUnavailableView("暂无日志", systemImage: "text.alignleft", description: Text("连接、切换线路和出错时会在这里留下记录。"))
            } else {
                List(store.log.reversed()) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.date, format: Self.timeFormat)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Image(systemName: entry.symbol)
                            .foregroundStyle(entry.tint)
                            .accessibilityLabel(entry.levelName)
                        Text(entry.message)
                            .font(.footnote)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("连接日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !store.log.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: exportText) {
                        Label("分享日志", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
    }

    private static let timeFormat = Date.FormatStyle()
        .hour(.twoDigits(amPM: .omitted))
        .minute(.twoDigits)
        .second(.twoDigits)

    /// Oldest first, one line per entry.
    private var exportText: String {
        store.log
            .map { "\($0.date.formatted(Self.timeFormat)) [\($0.level)] \($0.message)" }
            .joined(separator: "\n")
    }
}

private extension LogEntry {
    var symbol: String {
        switch level {
        case "error": "xmark.octagon"
        case "warn": "exclamationmark.triangle"
        default: "info.circle"
        }
    }

    var tint: Color {
        switch level {
        case "error": .red
        case "warn": .orange
        default: .secondary
        }
    }

    var levelName: String {
        switch level {
        case "error": "错误"
        case "warn": "警告"
        default: "信息"
        }
    }
}
