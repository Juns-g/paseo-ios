import Foundation

/// A host's connection as the screens show it. Relays drop and come back, routes switch, the SDK
/// reconnects on its own: a few seconds without a connection is ordinary, so shown content stays put,
/// nothing reloads and nothing says "offline" until the host has been away for `grace`.
public struct ConnectionPresence: Equatable, Sendable {
    public static let grace: TimeInterval = 3

    /// Connected, or connected before and away for less than `grace`. Loads key off this.
    public private(set) var isOnline = false
    /// Away for at least `grace` (including a first connect that takes that long). Notices key off this.
    public private(set) var isOffline = false
    public private(set) var hasBeenOnline = false
    /// When the connection went away (nil while connected).
    public private(set) var downSince: Date?

    public init() {}

    /// The connection changed. Returns when `settle` should run (the end of the grace), if pending.
    public mutating func update(connected: Bool, now: Date) -> Date? {
        if connected {
            isOnline = true
            isOffline = false
            hasBeenOnline = true
            downSince = nil
            return nil
        }
        if downSince == nil { downSince = now }
        let deadline = downSince! + Self.grace
        if now >= deadline {
            settle(now: now)
            return nil
        }
        return deadline
    }

    /// The grace ran out while still away: offline.
    public mutating func settle(now: Date) {
        guard let downSince, now >= downSince + Self.grace else { return }
        isOnline = false
        isOffline = true
    }
}

/// Something a screen loads from its host (a directory, the terminal list, the machine overview),
/// kept through reloads: a reload that fails, or a connection that drops, leaves what is shown alone.
/// Only a first load with nothing to show shows a spinner, an error or "offline".
public struct RetainedLoad<Value: Sendable>: Sendable {
    public private(set) var value: Value?
    /// Why the first load failed (nothing to show).
    public private(set) var error: String?
    /// Why the latest reload failed while `value` stayed shown.
    public private(set) var staleError: String?

    public init(_ value: Value? = nil) { self.value = value }

    public mutating func succeed(_ value: Value) {
        self.value = value
        error = nil
        staleError = nil
    }

    public mutating func fail(_ message: String) {
        if value == nil { error = message } else { staleError = message }
    }

    /// Changes the shown value in place (a terminal added or ended here).
    public mutating func modify(_ change: (inout Value) -> Void) {
        guard var current = value else { return }
        change(&current)
        value = current
    }

    public enum Display {
        case loading
        case loaded(Value)
        case failed(String)
        case offline
    }

    /// What to show: anything loaded wins, whatever the connection; then "offline" once the host has
    /// been away past the grace; then a first load's error; else a spinner.
    public func display(isOffline: Bool) -> Display {
        if let value { return .loaded(value) }
        if isOffline { return .offline }
        if let error { return .failed(error) }
        return .loading
    }
}

/// The client id a route check (测试延迟, adding a host or route) connects with. The daemon keys a
/// session by client id, so a check with the app's own id joined the live session as a second socket;
/// its own id keeps checks out of it.
public enum ProbeIdentity {
    public static func clientId(for appClientId: String) -> String { "\(appClientId)-probe" }
}
