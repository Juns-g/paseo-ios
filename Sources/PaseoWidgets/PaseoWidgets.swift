import ActivityKit
import PaseoLiveActivity
import SwiftUI
import WidgetKit

// The widget extension: the conversations' Live Activities (lock screen and Dynamic Island) and the
// home-screen status widget (StatusWidget.swift).
// Packed by xtool as `PaseoWidgets.appex` inside the app (xtool.yml `extensions`).

@main
struct PaseoWidgetBundle: WidgetBundle {
    var body: some Widget {
        AgentActivityWidget()
        StatusWidget()
    }
}

struct AgentActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .widgetURL(context.attributes.link)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(state.statusText, systemImage: state.symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(state.tint)
                        .labelStyle(.titleAndIcon)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(state.hostName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(state.agentTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    BottomLine(state: state)
                }
            } compactLeading: {
                Image(systemName: state.symbol)
                    .foregroundStyle(state.tint)
            } compactTrailing: {
                if state.status == .running {
                    Text(timerInterval: state.updated...Date.distantFuture, countsDown: false)
                        .monospacedDigit()
                        .frame(maxWidth: 44)
                        .font(.caption2)
                } else {
                    Text(state.shortText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(state.tint)
                }
            } minimal: {
                Image(systemName: state.symbol)
                    .foregroundStyle(state.tint)
            }
            .widgetURL(context.attributes.link)
            .keylineTint(state.tint)
        }
    }
}

private struct LockScreenView: View {
    let state: AgentActivityState

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: state.symbol)
                .font(.title2)
                .foregroundStyle(state.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(state.agentTitle).font(.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(state.hostName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                BottomLine(state: state)
            }
        }
        .padding(16)
    }
}

private struct BottomLine: View {
    let state: AgentActivityState

    var body: some View {
        HStack(spacing: 6) {
            Text(state.statusText).foregroundStyle(state.tint)
            if let detail = state.detail, !detail.isEmpty {
                Text(detail).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if state.status == .running {
                Text(timerInterval: state.updated...Date.distantFuture, countsDown: false)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .font(.subheadline)
    }
}

private extension AgentActivityState {
    var symbol: String {
        switch status {
        case .running: "ellipsis.circle"
        case .waiting: "hand.raised.circle.fill"
        case .done: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch status {
        case .running: .blue
        case .waiting: .orange
        case .done: .green
        case .error: .red
        }
    }

    var shortText: String {
        switch status {
        case .running: "运行"
        case .waiting: "待批"
        case .done: "完成"
        case .error: "出错"
        }
    }
}
