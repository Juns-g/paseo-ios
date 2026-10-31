// Adapted from monocode/mobile/src/features/workspace/WorkspaceProvider.tsx (showQuestion /
// answerQuestion, commits 499f844 and d7da0ae; MIT, Copyright (c) 2026 Nick).
import Foundation

/// Which pending permissions a conversation's cards show. Each request gets a token when it appears
/// (or comes back changed under the same id); answering hides that token only, so the next request
/// shows at once, and a later request that reuses the id starts a fresh card instead of staying hidden.
public struct PromptTracker: Equatable, Sendable {
    private struct Shown: Equatable, Sendable {
        var request: PermissionRequest
        var token: Int
    }

    private var shown: [AgentRef: [String: Shown]] = [:]
    private var answered: Set<Int> = []
    private var nextToken = 0

    public init() {}

    /// The agent's current pending list (empty once it has none or is gone).
    public mutating func observe(_ ref: AgentRef, pending: [PermissionRequest]) {
        let previous = shown[ref] ?? [:]
        guard !(previous.isEmpty && pending.isEmpty) else { return }
        var next: [String: Shown] = [:]
        for request in pending {
            if let known = previous[request.id], known.request == request {
                next[request.id] = known
            } else {
                // New, or the same id asking something else: a fresh card.
                nextToken += 1
                next[request.id] = Shown(request: request, token: nextToken)
            }
        }
        // Gone from the daemon: a later request may reuse the id.
        for (id, old) in previous where next[id]?.token != old.token { answered.remove(old.token) }
        shown[ref] = next.isEmpty ? nil : next
    }

    public func token(for requestID: String, of ref: AgentRef) -> Int? {
        shown[ref]?[requestID]?.token
    }

    /// The pending requests still to answer here, in the daemon's order.
    public func visible(_ pending: [PermissionRequest], of ref: AgentRef) -> [PermissionRequest] {
        guard let known = shown[ref] else { return pending }
        return pending.filter { request in
            guard let entry = known[request.id] else { return true }
            return !answered.contains(entry.token)
        }
    }

    /// Hides the card that was answered, unless the request has since been replaced.
    public mutating func markAnswered(_ requestID: String, of ref: AgentRef, token: Int) {
        guard shown[ref]?[requestID]?.token == token else { return }
        answered.insert(token)
    }
}
