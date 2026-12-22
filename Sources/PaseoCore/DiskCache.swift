import Foundation

/// Per-host JSON cache in Application Support so launch shows content before the
/// daemon answers. Writes happen off the main thread; the cache is disposable.
public struct DiskCache: Sendable {
    /// Rows kept per agent: enough to fill the screen on open.
    public static let timelineTail = 80

    private let directory: URL

    /// Bump when cached models change shape; older files are then ignored and cleared.
    private static let version = "v2"
    private static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Paseo", isDirectory: true)

    public init(hostID: UUID) {
        directory = Self.root.appendingPathComponent("\(Self.version)/\(hostID.uuidString)", isDirectory: true)
    }

    init(directory: URL) { self.directory = directory }

    /// Bytes used by every host's cache.
    public static func totalSize() -> Int {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])
        return (files?.allObjects as? [URL] ?? []).reduce(0) { total, url in
            total + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// Removes every host's cache, including formats from older versions.
    public static func clearAll() {
        // Synchronous, after any pending write, so the size shown right after is right.
        io.sync { try? FileManager.default.removeItem(at: root) }
    }

    public func loadAgents() -> [AgentSummary] {
        read([AgentSummary].self, "agents.json") ?? []
    }

    public func saveAgents(_ agents: [AgentSummary]) {
        write(agents, "agents.json")
    }

    /// workspaceId → pinnedAt (ms).
    public func loadPins() -> [String: Double] {
        read([String: Double].self, "pins.json") ?? [:]
    }

    public func savePins(_ pins: [String: Double]) {
        write(pins, "pins.json")
    }

    /// The 用量 page's last read, shown while the host is offline.
    public func loadUsage() -> HostUsage? {
        read(HostUsage.self, "usage.json")
    }

    public func saveUsage(_ usage: HostUsage) {
        write(usage, "usage.json")
    }

    public func loadTimeline(agentId: String) -> TimelineBuffer? {
        read(TimelineBuffer.self, "timelines/\(fileName(agentId)).json")
    }

    public func saveTimeline(_ buffer: TimelineBuffer, agentId: String) {
        write(buffer.tail(Self.timelineTail), "timelines/\(fileName(agentId)).json")
    }

    public func removeAll() {
        let directory = directory
        Self.io.async { try? FileManager.default.removeItem(at: directory) }
    }

    /// One serial queue for every cache write and removal, so a removal never races a write.
    private static let io = DispatchQueue(label: AppIdentity.scoped("cache"), qos: .utility)

    private func fileName(_ agentId: String) -> String {
        agentId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? agentId
    }

    private func read<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(path)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write<T: Encodable & Sendable>(_ value: T, _ path: String) {
        let url = directory.appendingPathComponent(path)
        Self.io.async {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }
}
