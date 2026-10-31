import PaseoCore
import SwiftUI

/// A small floating glass capsule for each host that is not connected. In a conversation only its
/// own host matters; the list shows every enabled host, so one slow or offline Mac never hides
/// the others' state (and never blocks their rows).
struct ConnectionBanner: View {
    /// Only this host (a conversation's); nil shows every enabled host.
    var hostID: UUID?
    @Environment(AppStore.self) private var store

    var body: some View {
        let sessions = hostID.map { id in store.sessions[id].map { [$0] } ?? [] } ?? store.enabledSessions
        let named = hostID == nil && store.enabledSessions.count > 1
        VStack(spacing: 0) {
            ForEach(sessions.filter { $0.connection != .connected }, id: \.id) { session in
                banner(session, named: named)
            }
        }
    }

    @ViewBuilder
    private func banner(_ session: HostSession, named: Bool) -> some View {
        let name = named ? "\(session.host.name) " : ""
        switch session.connection {
        case .connected:
            EmptyView()
        case .idle, .connecting:
            capsule {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("\(name)正在连接…")
                }
                .foregroundStyle(.secondary)
            }
        case .disconnected(let error):
            Button {
                session.reconnectIfNeeded()
            } label: {
                capsule {
                    Label(error.map { "\(name)连接已断开：\($0)" } ?? "\(name)连接已断开，轻点重试", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func capsule(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(.footnote.weight(.medium))
            .lineLimit(2)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal)
            .padding(.vertical, 4)
    }
}
