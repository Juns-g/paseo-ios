import Foundation
import PaseoLiveActivity

extension AgentActivityState {
    /// A conversation's Live Activity state, from its list entry (the same rule the daemon's pushes
    /// follow: waiting on a pending approval or question, running, error, else done).
    /// `previous` keeps the running clock from restarting on every update.
    public init(agent: AgentSummary, hostName: String, previous: AgentActivityState? = nil, now: Date = .now) {
        let status: Status
        var detail: String?
        if let pending = agent.pendingPermissions.first {
            status = .waiting
            detail = pending.title
        } else if agent.bucket == .needsInput || agent.attentionReason == "permission" {
            status = .waiting
        } else if agent.isRunning || agent.bucket == .running || agent.status == "initializing" {
            status = .running
        } else if agent.bucket == .failed || agent.status == "error" {
            status = .error
            detail = agent.lastError
        } else {
            status = .done
        }
        let updatedAt: Double
        if status == .running {
            if let previous, previous.status == .running {
                updatedAt = previous.updatedAt
            } else {
                updatedAt = agent.lastUserMessageAt.map { $0 / 1000 } ?? now.timeIntervalSince1970
            }
        } else {
            updatedAt = now.timeIntervalSince1970
        }
        self.init(status: status, agentTitle: agent.displayTitle, hostName: hostName,
                  detail: detail.map { String($0.prefix(120)) }, updatedAt: updatedAt)
    }

    /// Whether moving from `old` to `self` is worth an update (the clock and wording aside).
    public func differs(from old: AgentActivityState?) -> Bool {
        guard let old else { return true }
        return status != old.status || agentTitle != old.agentTitle || detail != old.detail || hostName != old.hostName
    }
}
