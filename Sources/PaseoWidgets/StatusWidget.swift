import PaseoLiveActivity
import SwiftUI
import WidgetKit

// The home-screen widget (small and medium): running and waiting conversations across hosts, and
// the busiest provider quotas. It reads the snapshot the app writes into the App Group; the app
// reloads the timeline whenever the snapshot changes.

struct StatusEntry: TimelineEntry {
    let date: Date
    /// nil: the app hasn't written one (or the App Group isn't provisioned).
    let snapshot: WidgetSnapshot?
}

struct StatusProvider: TimelineProvider {
    func placeholder(in context: Context) -> StatusEntry {
        StatusEntry(date: .now, snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (StatusEntry) -> Void) {
        completion(StatusEntry(date: .now, snapshot: context.isPreview ? WidgetSnapshot.load() ?? .placeholder : WidgetSnapshot.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StatusEntry>) -> Void) {
        // The app pushes changes; this only lets "updated … ago" and reset times age.
        let entry = StatusEntry(date: .now, snapshot: WidgetSnapshot.load())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PaseoStatus", provider: StatusProvider()) { entry in
            StatusWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Paseo 状态")
        .description("进行中、等你处理的会话，以及各服务的额度。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct StatusWidgetView: View {
    let entry: StatusEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let snapshot = entry.snapshot {
            Group {
                switch family {
                case .systemMedium: medium(snapshot)
                default: small(snapshot)
                }
            }
            .widgetURL(snapshot.tapURL)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right").font(.title2).foregroundStyle(.tint)
                Spacer()
                Text("打开 Paseo 以更新").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func small(_ s: WidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            counts(s)
            Spacer(minLength: 0)
            if s.meters.isEmpty {
                updated(s)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(s.meters.enumerated()), id: \.offset) { _, meter in MeterRow(meter: meter, compact: true) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func medium(_ s: WidgetSnapshot) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                counts(s)
                Spacer(minLength: 0)
                ForEach(Array(s.conversations.prefix(2).enumerated()), id: \.offset) { _, conversation in
                    if let link = conversation.link {
                        Link(destination: link) { ConversationRow(conversation: conversation) }
                    }
                }
                if s.conversations.isEmpty { updated(s) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if !s.meters.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(s.meters.enumerated()), id: \.offset) { _, meter in MeterRow(meter: meter, compact: false) }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func counts(_ s: WidgetSnapshot) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            count(s.running, "进行中", .blue)
            count(s.waiting, "等你处理", s.waiting > 0 ? .orange : .secondary)
        }
    }

    private func count(_ value: Int, _ title: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(value)").font(.title.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func updated(_ s: WidgetSnapshot) -> some View {
        Text("更新于 \(s.updatedAt, style: .relative)前")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
    }
}

private struct ConversationRow: View {
    let conversation: WidgetSnapshot.Conversation

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: conversation.waiting ? "hand.raised.fill" : "circle.dotted")
                .font(.caption2)
                .foregroundStyle(conversation.waiting ? .orange : .blue)
            Text(conversation.title).font(.caption).lineLimit(1)
        }
    }
}

private struct MeterRow: View {
    let meter: WidgetSnapshot.Meter
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(meter.name).lineLimit(1)
                Text(meter.window).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(meter.percentText).monospacedDigit().fontWeight(.semibold)
            }
            .font(.caption2)
            ProgressView(value: meter.used)
                .tint(meter.used > 0.9 ? .red : meter.used > 0.75 ? .orange : .accentColor)
            if !compact, let resetsAt = meter.resetsAt, resetsAt > .now {
                Text("\(resetsAt, style: .relative)后重置")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
    }
}
