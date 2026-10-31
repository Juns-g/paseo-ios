import Foundation

/// The app's bundle identifier, set in `xtool.yml` (`bundleID`). Queue labels, the log subsystem and the
/// Keychain service are derived from it, so a fork changes only that one line. Outside an app bundle
/// (unit tests, `paseo-probe`) it falls back to a neutral name.
public enum AppIdentity {
    public static let id: String = Bundle.main.bundleIdentifier ?? "paseo-ios"

    /// "<bundle id>.<suffix>", e.g. a dispatch queue label.
    public static func scoped(_ suffix: String) -> String { "\(id).\(suffix)" }
}
