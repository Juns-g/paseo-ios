// Adapted from monocode/mobile/src/features/sessions/TurnMetricsSheet.tsx (MIT, Copyright (c) 2026 Nick).
import PaseoCore
import SwiftUI

/// One turn's numbers, as Monocode's metrics sheet. Monocode shows token counts and cache hits; Paseo does not
/// report those per turn, so this shows what the transcript has: model, time taken, what the work did,
/// and how full the context window is.
struct TurnMetricsSheet: View {
    let model: String?
    /// Seconds.
    let duration: Double?
    let summary: WorkSummary
    /// Milliseconds since 1970.
    let completedAt: Double?
    let contextUsed: Int?
    let contextMax: Int?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("回合详情")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let completedAt {
                        Text("完成于 \(Self.clock(completedAt))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                group(nil, turnRows)
                group("工作", workRows)
                group("上下文", contextRows)
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .presentationDetents([.medium, .large])
        .presentationSizing(.form)
        .presentationDragIndicator(.visible)
    }

    // MARK: Rows

    private var turnRows: [Row] {
        var rows: [Row] = []
        if let model, !model.isEmpty { rows.append(Row("模型", model)) }
        if let duration, duration >= 0 { rows.append(Row("用时", Self.formatDuration(duration))) }
        return rows
    }

    private var workRows: [Row] {
        let counts: [(String, Int, String)] = [
            ("思考", summary.thoughts, "次"),
            ("编辑文件", summary.editedFiles, "个"),
            ("运行命令", summary.commands, "条"),
            ("读取文件", summary.readFiles, "个"),
            ("搜索", summary.searches, "次"),
            ("其他工具", summary.otherTools, "个"),
            ("失败的工具调用", summary.failedTools, "个"),
            ("消息", summary.messages, "条"),
        ]
        return counts.filter { $0.1 > 0 }.map { Row($0.0, "\($0.1) \($0.2)") }
    }

    private var contextRows: [Row] {
        guard let used = contextUsed, let max = contextMax, max > 0 else { return [] }
        let percent = Int((Double(used) / Double(max) * 100).rounded())
        return [
            Row("已使用", "\(percent)%"),
            Row("词元", "\(Self.compact(used)) / \(Self.compact(max))"),
        ]
    }

    // MARK: Layout

    private struct Row: Identifiable {
        var id: String { label }
        let label: String
        let value: String

        init(_ label: String, _ value: String) {
            self.label = label
            self.value = value
        }
    }

    @ViewBuilder private func group(_ title: String?, _ rows: [Row]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if let title {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                }
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { offset, row in
                        if offset > 0 { Divider().padding(.leading, 16) }
                        HStack(alignment: .firstTextBaseline) {
                            Text(row.label)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            Text(row.value)
                                .fontWeight(.medium)
                                .monospacedDigit()
                                .multilineTextAlignment(.trailing)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                    }
                }
                .background(.primary.opacity(0.07), in: .rect(cornerRadius: 20))
            }
        }
    }

    // MARK: Formatting

    /// "45秒", "1分33秒", "2分", "1小时2分".
    static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total)秒" }
        if total < 3600 {
            let rest = total % 60
            return rest == 0 ? "\(total / 60)分" : "\(total / 60)分\(rest)秒"
        }
        let minutes = (total % 3600) / 60
        return minutes == 0 ? "\(total / 3600)小时" : "\(total / 3600)小时\(minutes)分"
    }

    /// "950", "12.3K", "1.2M".
    static func compact(_ value: Int) -> String {
        func scaled(_ divisor: Double, _ suffix: String) -> String {
            let text = String(format: "%.1f", Double(value) / divisor)
            return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + suffix
        }
        if value >= 1_000_000 { return scaled(1_000_000, "M") }
        if value >= 1000 { return scaled(1000, "K") }
        return String(value)
    }

    private static func clock(_ milliseconds: Double) -> String {
        let date = Date(timeIntervalSince1970: milliseconds / 1000)
        if Calendar.current.isDateInToday(date) { return date.formatted(.dateTime.hour().minute()) }
        return date.formatted(.dateTime.month().day().hour().minute())
    }
}
