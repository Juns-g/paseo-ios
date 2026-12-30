// Adapted from paseo/packages/app/src/composer/actions.ts (queueComposerMessage,
// sendQueuedComposerMessageNow), composer/input/state.ts and runtime/host-runtime.ts
// (drainQueuedAgentMessage), Apache-2.0, Copyright (c) 2025-present Mohamed Boudra; the paused
// queue follows the Paseo fork of Monocode (98f900c1, "queue and steer follow-ups while a turn is running").
import Foundation

/// What sending does while a turn runs, as the official app's `sendBehavior` setting.
public enum SendBehavior: String, CaseIterable, Sendable {
    /// Add the message to the running turn.
    case steer
    /// Stop the running turn and start a new one with the message.
    case interrupt
    /// Queue the message behind the active turn.
    case queue

    public enum Decision: Equatable, Sendable {
        case send(steer: Bool)
        case queue
        case serverQueue
    }

    /// The default action, or the alternate one (the send button's long press). Queueing behind a
    /// pending permission would strand the message (the turn waits on the answer), so that sends.
    public func decide(isRunning: Bool, hasPendingPermission: Bool, alternate: Bool = false) -> Decision {
        guard isRunning else { return .send(steer: self != .interrupt) }
        let queues = (self == .queue) != alternate
        if queues, !hasPendingPermission { return .queue }
        // Sending now from the queue setting interrupts, as the official app does.
        return .send(steer: self == .steer)
    }

    /// What the long press offers while a turn runs, or nil when it would do the same thing.
    public func alternateTitle(isRunning: Bool, hasPendingPermission: Bool) -> String? {
        guard isRunning else { return nil }
        if self == .queue { return hasPendingPermission ? nil : "立即发送（中断当前回合）" }
        return hasPendingPermission ? nil : "加入队列，回合结束后发送"
    }
}

/// One message held for the end of the running turn. The id doubles as the daemon's message id,
/// so retrying the same message is idempotent.
public struct QueuedMessage: Identifiable, Equatable, Sendable {
    public let id: String
    public var text: String
    /// Why the last attempt failed.
    public var error: String?

    public init(id: String = UUID().uuidString, text: String, error: String? = nil) {
        self.id = id
        self.text = text
        self.error = error
    }
}

/// One conversation's queue, held only on this phone (as the official app's session store).
/// Messages go one at a time, oldest first, when the agent is idle with nothing to answer.
public struct FollowUpQueue: Equatable, Sendable {
    public enum Pause: Equatable, Sendable {
        /// The user stopped the turn; sending the next message right after would surprise them.
        case stopped
        /// A message failed; it is back at the front with its error until the user retries.
        case failed
    }

    public private(set) var items: [QueuedMessage] = []
    public private(set) var paused: Pause?
    /// The message being sent; it is off the list until it fails.
    public private(set) var inFlight: QueuedMessage?

    public init() {}

    public var isEmpty: Bool { items.isEmpty && inFlight == nil }

    @discardableResult
    public mutating func enqueue(_ text: String, id: String = UUID().uuidString) -> QueuedMessage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let message = QueuedMessage(id: id, text: trimmed)
        items.append(message)
        return message
    }

    /// Takes a message off the queue (to edit it in the composer, or to drop it).
    @discardableResult
    public mutating func remove(_ id: String) -> QueuedMessage? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let message = items.remove(at: index)
        if items.isEmpty { paused = nil }
        return message
    }

    /// The next message to send now, taken off the queue; nil while the turn runs, a permission
    /// waits, the queue is paused, or a message is already on its way.
    public mutating func takeNext(isRunning: Bool, hasPendingPermission: Bool) -> QueuedMessage? {
        guard !isRunning, !hasPendingPermission, paused == nil, inFlight == nil, !items.isEmpty else { return nil }
        let message = items.removeFirst()
        inFlight = message
        return message
    }

    /// "立即引导": one message now, ahead of the rest, whatever the turn is doing.
    public mutating func take(_ id: String) -> QueuedMessage? {
        guard inFlight == nil, let message = remove(id) else { return nil }
        inFlight = message
        return message
    }

    public mutating func delivered(_ id: String) {
        if inFlight?.id == id { inFlight = nil }
        if items.isEmpty { paused = nil }
    }

    /// Back at the front, with its error, and the queue waits for the user.
    public mutating func failed(_ id: String, error: String) {
        guard var message = inFlight, message.id == id else { return }
        inFlight = nil
        message.error = error
        items.insert(message, at: 0)
        paused = .failed
    }

    /// The user stopped the turn.
    public mutating func pause() {
        if !items.isEmpty { paused = .stopped }
    }

    public mutating func resume() {
        paused = nil
        for index in items.indices { items[index].error = nil }
    }
}

/// A 0.22 send acknowledges admission. Its only explicit delivery status is queued.
public struct MessageAdmission: Decodable, Sendable {
    public var deliveryStatus: String?
    public var guidance: String?
    public var queued: Bool { deliveryStatus == "queued" }
}

/// An authoritative snapshot of an agent's server queue, delivered by the SDK sync store.
public struct ServerQueue: Decodable, Equatable, Sendable {
    public struct Item: Decodable, Equatable, Sendable, Identifiable {
        public var id: String
        public var text: String
        public var dispatching: Bool
        public var attachmentCount: Int
        public var sender: String?
        public var providerSwitch: String?
        public var canEdit: Bool { sender == nil && providerSwitch == nil }
    }

    public var status: String
    public var error: String?
    public var held: Bool
    public var items: [Item]
    public var isCurrent: Bool { status == "ready" }
    public var promotableItem: Item? {
        guard isCurrent, let first = items.first, !first.dispatching else { return nil }
        return first
    }
}

/// Attachment objects are retained at the wire boundary when moving a queue row to the composer.
public struct QueuedDraft: Decodable, Sendable {
    public let text: String
    public let attachments: [String]
}
