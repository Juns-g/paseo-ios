import Foundation
#if os(iOS)
import ActivityKit
#endif

/// A conversation's state as its Live Activity shows it. The JSON shape is the contract with the
/// daemon's `liveactivity` pushes (fork F2): `{status, agentTitle, hostName, detail?, updatedAt}`.
public struct AgentActivityState: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Hashable, Sendable {
        case running
        /// Waiting for an approval or an answer.
        case waiting
        case done
        case error

        public var isFinal: Bool { self == .done || self == .error }
    }

    public var status: Status
    public var agentTitle: String
    public var hostName: String
    /// What it waits for, or the error.
    public var detail: String?
    /// Seconds since 1970.
    public var updatedAt: Double

    public init(status: Status, agentTitle: String, hostName: String, detail: String? = nil, updatedAt: Double) {
        self.status = status
        self.agentTitle = agentTitle
        self.hostName = hostName
        self.detail = detail
        self.updatedAt = updatedAt
    }

    public var updated: Date { Date(timeIntervalSince1970: updatedAt) }

    private enum CodingKeys: String, CodingKey { case status, agentTitle, hostName, detail, updatedAt }

    /// `updatedAt` may come as seconds or milliseconds since 1970, or an ISO 8601 string; an unknown
    /// status reads as running rather than failing the whole update.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = (try? c.decode(Status.self, forKey: .status)) ?? .running
        agentTitle = (try? c.decode(String.self, forKey: .agentTitle)) ?? ""
        hostName = (try? c.decode(String.self, forKey: .hostName)) ?? ""
        detail = try? c.decodeIfPresent(String.self, forKey: .detail)
        if let number = try? c.decode(Double.self, forKey: .updatedAt) {
            updatedAt = number > 100_000_000_000 ? number / 1000 : number
        } else if let text = try? c.decode(String.self, forKey: .updatedAt) {
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let date = fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
            updatedAt = date?.timeIntervalSince1970 ?? 0
        } else {
            updatedAt = 0
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encode(agentTitle, forKey: .agentTitle)
        try c.encode(hostName, forKey: .hostName)
        try c.encodeIfPresent(detail, forKey: .detail)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    /// "运行中" / "等你处理" / "已完成" / "出错了".
    public var statusText: String {
        switch status {
        case .running: "运行中"
        case .waiting: "等你处理"
        case .done: "已完成"
        case .error: "出错了"
        }
    }
}

/// Where tapping a Live Activity (or a notification) goes: `paseo://agent/<hostID>/<agentId>`.
public enum AgentLink {
    public static let scheme = "paseo"

    public static func url(hostID: String, agentId: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "agent"
        components.path = "/\(hostID)/\(agentId)"
        return components.url
    }

    /// (hostID, agentId) from a `paseo://agent/…` link.
    public static func parse(_ url: URL) -> (hostID: String, agentId: String)? {
        guard url.scheme == scheme, url.host == "agent" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }
}

#if os(iOS)
/// One conversation's Live Activity. The static part names the conversation; the state moves.
public struct AgentActivityAttributes: ActivityAttributes {
    public typealias ContentState = AgentActivityState

    public var hostID: String
    public var agentId: String

    public init(hostID: String, agentId: String) {
        self.hostID = hostID
        self.agentId = agentId
    }

    public var link: URL? { AgentLink.url(hostID: hostID, agentId: agentId) }
}
#endif
