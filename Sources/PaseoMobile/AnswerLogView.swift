import PaseoCore
import SwiftUI

/// The last 20 steps of answering from a notification's buttons (设置 › 通知 › 通知按钮记录): when each
/// press happened, how connecting went and how the answer ended. For finding where one stopped on a device.
struct AnswerLogView: View {
    @State private var log = AnswerLog()

    var body: some View {
        List {
            if log.entries.isEmpty {
                ContentUnavailableView("还没有记录", systemImage: "bell.badge",
                                       description: Text("在锁屏通知上点“批准”“拒绝”、选项或回复后，这里会列出每一步。"))
            }
            ForEach(log.entries.reversed()) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(entry.stage).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(entry.date, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute().second())
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.result).font(.footnote).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("通知按钮记录")
        .navigationBarTitleDisplayMode(.inline)
        .task { log = AnswerLog.load() }
        .refreshable { log = AnswerLog.load() }
    }
}
