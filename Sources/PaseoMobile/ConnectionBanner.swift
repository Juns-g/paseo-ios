import PaseoCore
import SwiftUI

/// One small floating glass capsule over the top of the content (it never pushes the list down) for
/// the hosts that have been away for longer than `ConnectionPresence.grace`. Routine drops — a relay
/// hiccup, a route switch, the SDK reconnecting — stay silent. In a conversation only its own host
/// counts; the list merges every enabled host into one line.
struct ConnectionBanner: View {
    /// Only this host (a conversation's); nil means every enabled host.
    var hostID: UUID?
    @Environment(AppStore.self) private var store

    var body: some View {
        let sessions = hostID.map { id in store.sessions[id].map { [$0] } ?? [] } ?? store.enabledSessions
        let away = sessions.filter(\.isOffline)
        if !away.isEmpty {
            let names = away.map(\.host.name).joined(separator: "、")
            let named = hostID == nil && store.enabledSessions.count > 1
            let connecting = away.allSatisfy { $0.isRetrying || $0.connection == .connecting || $0.connection == .idle }
            Button {
                for session in away { session.reconnectIfNeeded() }
            } label: {
                HStack(spacing: 8) {
                    if connecting {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "wifi.slash").foregroundStyle(.orange)
                    }
                    Text(text(names: named ? names : nil, connecting: connecting, sessions: away))
                        .lineLimit(1)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
            .buttonStyle(.plain)
            .disabled(connecting)
            .padding(.top, 4)
            .transition(.opacity)
            .accessibilityHint(connecting ? "" : "轻点重新连接")
        }
    }

    private func text(names: String?, connecting: Bool, sessions: [HostSession]) -> String {
        let who = names.map { "\($0) " } ?? ""
        if connecting, sessions.contains(where: { $0.isRetrying }) { return "\(who)正在自动重连…" }
        if connecting { return "正在连接 \(who.isEmpty ? "主机" : who)…" }
        if names == nil, case .disconnected(let error?) = sessions.first?.connection {
            return "未连接：\(error)"
        }
        return "\(who)未连接，轻点重试"
    }
}
