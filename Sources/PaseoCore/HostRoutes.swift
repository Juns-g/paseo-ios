// The model follows paseo/packages/app/src/types/host-connection.ts (HostProfile.connections, one host
// per daemon serverId) and utils/connection-selection.ts (Apache-2.0, Copyright (c) 2025-present
// Mohamed Boudra). The phone races its routes instead of probing latency on a timer.
import Foundation

/// One way to reach a host's daemon: on the LAN, or through the relay.
public struct HostRoute: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: HostConfig.Kind

    public init(id: UUID = UUID(), kind: HostConfig.Kind) {
        self.id = id
        self.kind = kind
    }

    public var title: String { kind == .pairing ? "中继" : "局域网" }
}

/// What a route is, for display: a LAN address, a Tailscale address, or the relay. Tailscale addresses are
/// direct routes too; they are told apart by address (100.64.0.0/10, `fd7a:115c:a1e0::/48`, `*.ts.net`).
/// Only the label is derived from the target; the address itself is never shown (it may hold a password).
public enum RouteLabel: String, Sendable, Equatable {
    case lan, tailscale, relay

    public init(kind: HostConfig.Kind, target: String?) {
        if kind == .pairing { self = .relay; return }
        self = target.flatMap(Self.host(of:)).map(Self.isTailscale) == true ? .tailscale : .lan
    }

    public var title: String {
        switch self {
        case .lan: "局域网"
        case .tailscale: "Tailscale"
        case .relay: "中继"
        }
    }

    public var detail: String {
        switch self {
        case .lan: "直连"
        case .tailscale: "直连 · Tailscale 网络"
        case .relay: "端到端加密"
        }
    }

    public var systemImage: String {
        switch self {
        case .lan: "wifi"
        case .tailscale: "point.3.connected.trianglepath.dotted"
        case .relay: "network.badge.shield.half.filled"
        }
    }

    /// The host part of `host:port`, `ws(s)://[user@]host[:port]/path?query`, or a bracketed IPv6 address.
    static func host(of target: String) -> String? {
        var text = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if let scheme = text.range(of: "://") { text = String(text[scheme.upperBound...]) }
        if let end = text.firstIndex(where: { "/?#".contains($0) }) { text = String(text[..<end]) }
        if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
        if text.hasPrefix("["), let close = text.firstIndex(of: "]") {
            return String(text[text.index(after: text.startIndex)..<close]).lowercased()
        }
        if text.filter({ $0 == ":" }).count == 1, let colon = text.lastIndex(of: ":") { text = String(text[..<colon]) }
        return text.isEmpty ? nil : text.lowercased()
    }

    static func isTailscale(_ host: String) -> Bool {
        if host.hasSuffix(".ts.net") { return true }
        if host.hasPrefix("fd7a:115c:a1e0:") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1])
    }
}

public enum RoutePlan {
    /// The routes a connect tries: only the pinned one when the user fixed one that still exists,
    /// else all of them (already in preference order).
    public static func candidates<T>(_ routes: [(route: HostRoute, target: T)], pinned: UUID?) -> [(route: HostRoute, target: T)] {
        guard let pinned, let only = routes.first(where: { $0.route.id == pinned }) else { return routes }
        return [only]
    }

    /// The order routes are tried and preferred in: LAN before relay, then as added.
    public static func ordered(_ routes: [HostRoute]) -> [HostRoute] {
        routes.filter { $0.kind == .direct } + routes.filter { $0.kind != .direct }
    }

    public enum PathAction: Equatable, Sendable {
        case none
        /// Try the routes preferred over the current one; switch if one connects.
        case upgrade
        /// The current route can't work on this network; race them all now.
        case failover
    }

    /// What a network change means for a connected host.
    public static func onPathChange(active: HostConfig.Kind?, routeCount: Int, hasLocalNetwork: Bool) -> PathAction {
        guard routeCount > 1, let active else { return .none }
        if active == .direct { return hasLocalNetwork ? .none : .failover }
        return hasLocalNetwork ? .upgrade : .none
    }
}

/// Routes connecting side by side, indexed in preference order (0 = most preferred). The first to
/// connect wins, unless a more preferred one is still on its way: it gets a short window (about
/// 300 ms from the first success) to connect too, so LAN wins when both are up.
public struct RouteRace: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case pending, connected, failed }

    public enum Decision: Equatable, Sendable {
        case pending
        /// One connected; wait out the window for a preferred route.
        case wait
        case chosen(Int)
        case allFailed
    }

    public static let preferenceWindow: Duration = .milliseconds(300)

    public private(set) var outcomes: [Outcome]
    public private(set) var windowElapsed = false

    public init(count: Int) {
        outcomes = Array(repeating: .pending, count: count)
    }

    public mutating func record(_ index: Int, connected: Bool) {
        guard outcomes.indices.contains(index), outcomes[index] == .pending else { return }
        outcomes[index] = connected ? .connected : .failed
    }

    public mutating func closeWindow() { windowElapsed = true }

    public var decision: Decision {
        guard outcomes.contains(where: { $0 != .failed }) else { return .allFailed }
        guard let best = outcomes.firstIndex(of: .connected) else { return .pending }
        let preferredPending = outcomes[..<best].contains(.pending)
        return !preferredPending || windowElapsed ? .chosen(best) : .wait
    }
}

/// What adding a target does: a target reaching a daemon we already have becomes another route of
/// that host, as the official app keeps one host per `serverId`.
public enum HostMerge {
    public enum Decision: Equatable, Sendable {
        case create
        case attach(hostID: UUID)
        /// That exact target is already one of this host's routes.
        case alreadyAdded(hostID: UUID)
    }

    public static func decide(serverId: String?, target: String, hosts: [HostConfig], targetOf: (UUID) -> String?) -> Decision {
        let wanted = normalized(target)
        for host in hosts where host.routes.contains(where: { targetOf($0.id).map(normalized) == wanted }) {
            return .alreadyAdded(hostID: host.id)
        }
        if let serverId, let host = hosts.first(where: { $0.serverId == serverId }) {
            return .attach(hostID: host.id)
        }
        return .create
    }

    private static func normalized(_ target: String) -> String {
        target.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
