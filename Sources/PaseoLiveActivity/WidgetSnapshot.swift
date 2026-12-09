import Foundation

/// What the home-screen widget shows: conversation counts across hosts and the busiest provider
/// quotas. The app writes it into the App Group's shared defaults when it is in front (and on its
/// list or usage refreshes); the widget only reads it.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// The App Group shared by the app (`page.juns.paseo`) and the widget extension.
    public static let appGroup = "group.page.juns.paseo"
    static let key = "widgetSnapshot.v1"

    /// A conversation the widget can open.
    public struct Conversation: Codable, Equatable, Sendable {
        public var hostID: String
        public var agentId: String
        public var title: String
        /// Waiting on you (an approval or question), else running.
        public var waiting: Bool

        public init(hostID: String, agentId: String, title: String, waiting: Bool) {
            self.hostID = hostID
            self.agentId = agentId
            self.title = title
            self.waiting = waiting
        }

        public var link: URL? { AgentLink.url(hostID: hostID, agentId: agentId) }
    }

    /// One provider's tightest quota window.
    public struct Meter: Codable, Equatable, Sendable {
        public var name: String
        /// "5h", "周"…
        public var window: String
        /// 0…1.
        public var used: Double
        public var resetsAt: Date?

        public init(name: String, window: String, used: Double, resetsAt: Date?) {
            self.name = name
            self.window = window
            self.used = used
            self.resetsAt = resetsAt
        }

        public var percentText: String { "\(Int((used * 100).rounded()))%" }
    }

    public var running: Int
    public var waiting: Int
    /// Waiting ones first, then running, newest first; at most 3.
    public var conversations: [Conversation]
    /// At most 3.
    public var meters: [Meter]
    /// When the usage was read (nil: never).
    public var usageReadAt: Date?
    public var updatedAt: Date

    public init(running: Int, waiting: Int, conversations: [Conversation], meters: [Meter],
                usageReadAt: Date?, updatedAt: Date = .now) {
        self.running = running
        self.waiting = waiting
        self.conversations = Array(conversations.prefix(3))
        self.meters = Array(meters.prefix(3))
        self.usageReadAt = usageReadAt
        self.updatedAt = updatedAt
    }

    /// Where a tap on the widget goes: the first conversation, else just the app.
    public var tapURL: URL {
        conversations.first?.link ?? URL(string: "\(AgentLink.scheme)://open")!
    }

    /// Same content, whenever written (no widget reload is needed for a newer stamp alone).
    public func sameContent(as other: WidgetSnapshot?) -> Bool {
        guard var other else { return false }
        other.updatedAt = updatedAt
        return other == self
    }

    public static let placeholder = WidgetSnapshot(
        running: 2, waiting: 1,
        conversations: [Conversation(hostID: "", agentId: "", title: "整理用量页", waiting: true)],
        meters: [Meter(name: "Codex", window: "周", used: 0.62, resetsAt: nil),
                 Meter(name: "Claude", window: "5h", used: 0.3, resetsAt: nil)],
        usageReadAt: nil)

    // MARK: - Storage

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    public static func decode(_ data: Data) -> WidgetSnapshot? { try? JSONDecoder().decode(WidgetSnapshot.self, from: data) }

    /// The App Group's defaults (the app's own when the group isn't provisioned: then the widget
    /// sees nothing and shows its "open the app" state).
    public static var sharedDefaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    public static func load(from defaults: UserDefaults? = sharedDefaults) -> WidgetSnapshot? {
        defaults?.data(forKey: key).flatMap(decode)
    }

    /// Saves it; returns whether the content changed (so the caller reloads the widget's timeline).
    @discardableResult
    public func save(to defaults: UserDefaults? = sharedDefaults) -> Bool {
        guard let defaults, let data = try? encoded() else { return false }
        let changed = !sameContent(as: Self.load(from: defaults))
        defaults.set(data, forKey: Self.key)
        return changed
    }
}
