import Foundation

/// APNs environments, as the daemon's push tokens name them (`apns:<sandbox|production>:<hex>`).
public enum PushEnvironment: String, Sendable, Equatable {
    case sandbox, production

    /// From an `aps-environment` entitlement value ("development" / "production").
    public init?(entitlement value: String?) {
        switch value {
        case "development": self = .sandbox
        case "production": self = .production
        default: return nil
        }
    }

    /// The environment this build's push token belongs to, from its embedded provisioning profile.
    /// Development-signed builds (Xcode, xtool) carry `embedded.mobileprovision` with
    /// `aps-environment = development`. TestFlight and App Store builds carry no profile (Apple strips
    /// it), and their tokens are production. Nil when the profile exists but grants no push.
    public static func detect(provisioningProfile: Data?) -> PushEnvironment? {
        guard let profile = provisioningProfile else { return .production }
        return PushEnvironment(entitlement: apsEnvironment(inProvisioningProfile: profile))
    }

    /// `Entitlements.aps-environment` of a provisioning profile. The profile is a CMS envelope around
    /// an XML plist; the plist is cut out by its markers, no signature check (it's our own bundle).
    public static func apsEnvironment(inProvisioningProfile data: Data) -> String? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return nil }
        return entitlements["aps-environment"] as? String
    }
}

/// Push tokens as the daemon (the user's fork) registers them through `register_push_token`.
public enum PushToken {
    /// Lowercase hex of a device or Live Activity push token.
    public static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    /// A device token: `apns:<sandbox|production>:<hex>`.
    public static func device(_ token: Data, environment: PushEnvironment) -> String {
        "apns:\(environment.rawValue):\(hex(token))"
    }

    /// A Live Activity's update token: `apns-la:<sandbox|production>:<activityId>:<hex>` (agreed with the
    /// daemon side, F2).
    public static func liveActivity(_ token: Data, activityId: String, environment: PushEnvironment) -> String {
        "apns-la:\(environment.rawValue):\(activityId):\(hex(token))"
    }
}

/// What a tapped notification opens: the daemon (by `serverId`) and the conversation (`agentId`), as the
/// fork's APNs payload carries them at the top level beside `aps`.
public struct PushTarget: Equatable, Sendable {
    public var serverId: String?
    public var agentId: String?
    public var terminalId: String?
    public var cwd: String?
    public var workspaceId: String?

    public init(userInfo: [AnyHashable: Any]) {
        func string(_ key: String) -> String? {
            (userInfo[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        serverId = string("serverId")
        agentId = string("agentId")
        terminalId = string("terminalId")
        cwd = string("cwd")
        workspaceId = string("workspaceId")
    }
}

/// How the last push-token registration with one host went (shown in 设置 › 通知).
public enum PushRegistrationStatus: Equatable, Sendable {
    /// No token yet (permission not granted, or the build has no push entitlement).
    case noToken
    /// A token exists; waiting for the host to connect.
    case waiting
    /// Sent on this connection (`register_push_token` has no reply), at this time.
    case sent(Date)
    case failed(String)
}
