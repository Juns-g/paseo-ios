import Foundation
import PaseoLiveActivity

extension WidgetSnapshot {
    /// The widget's content from every enabled host's conversations and one host's usage.
    /// Archived conversations don't count. Waiting (an approval or question pending) wins over running.
    public init(agents: [AgentSummary], usage: HostUsage?, now: Date = .now) {
        let live = agents.filter { !$0.isArchived && $0.hostID != nil }
        let waiting = live.filter { !$0.pendingPermissions.isEmpty }
        let running = live.filter { $0.pendingPermissions.isEmpty && ($0.isRunning || $0.bucket == .running) }
        func row(_ agent: AgentSummary, waiting: Bool) -> Conversation {
            Conversation(hostID: agent.hostID!.uuidString, agentId: agent.id, title: agent.displayTitle, waiting: waiting)
        }
        let newest: (AgentSummary, AgentSummary) -> Bool = { $0.updatedAt > $1.updatedAt }
        let conversations = waiting.sorted(by: newest).map { row($0, waiting: true) }
            + running.sorted(by: newest).map { row($0, waiting: false) }
        let meters = (usage?.meters(limit: 3) ?? []).map { report, window in
            Meter(name: report.sourceLabel, window: window.compactLabel, used: window.usedFraction ?? 0,
                  resetsAt: window.resetsAt)
        }
        self.init(running: running.count, waiting: waiting.count, conversations: conversations, meters: meters,
                  usageReadAt: usage?.readAt, updatedAt: now)
    }
}
