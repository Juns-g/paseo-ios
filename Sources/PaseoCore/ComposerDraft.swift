import Foundation
import Observation

/// One conversation's in-memory composer. Snapshot the exact send before any suspension so
/// confirmation, failure, double taps and switching layouts cannot overwrite the next draft.
@MainActor @Observable public final class ComposerDraft<Photo: Identifiable> where Photo.ID == UUID {
    public struct Submission: Identifiable {
        public let id: String
        public let text: String
        public let images: [Photo]
        public let attachments: [String]
        public let decision: SendBehavior.Decision
        public fileprivate(set) var started = Date.now
        fileprivate let original: String

        /// The live timeline can echo a prompt before the host finishes starting its turn.
        /// A matching echo controls presentation only. The receipt still decides admission.
        public func hasEcho(in buffer: TimelineBuffer) -> Bool {
            buffer.rows.last(where: { $0.kind == .user })?.messageId == id
        }
    }

    private struct Input: Hashable, Sendable {
        let text: String
        let images: [UUID]
        let attachments: [String]
        let alternate: Bool
    }

    public var text = ""
    public var sourceAttachments: [String] = []
    public var images: [Photo] = []
    public var failure: String?
    public var isPerformingAction = false
    public var isSending: Bool { pending != nil || isPerformingAction }
    public private(set) var pending: Submission?
    public private(set) var failed: Submission?
    @ObservationIgnored private var identity = SendIdentity<Input>()
    @ObservationIgnored private var sentDecision: SendBehavior.Decision?

    public init() {}

    public func begin(alternate: Bool, decision: SendBehavior.Decision) -> Submission? {
        guard !isSending, failed == nil else { return nil }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || !images.isEmpty || !sourceAttachments.isEmpty else { return nil }
        let input = Input(text: message, images: images.map(\.id), attachments: sourceAttachments, alternate: alternate)
        let original = identity.existingKey(for: input) == nil ? decision : (sentDecision ?? decision)
        let submission = Submission(id: identity.key(for: input), text: message, images: images,
                                    attachments: sourceAttachments, decision: original, original: text)
        sentDecision = original
        pending = submission
        text = ""
        images = []
        sourceAttachments = []
        return submission
    }

    public func succeed() {
        pending = nil
        identity.reset()
        sentDecision = nil
    }

    public func fail() {
        failed = pending
        pending = nil
        if text.isEmpty, images.isEmpty, sourceAttachments.isEmpty { restore() }
    }

    /// A second draft was already in progress. Only combine them on an explicit edit.
    public func restore() {
        guard let failed else { return }
        text = [failed.original, text].filter { !$0.isEmpty }.joined(separator: "\n")
        images = failed.images + images
        sourceAttachments = failed.attachments + sourceAttachments
        self.failed = nil
    }

    public func retry() -> Submission? {
        guard !isSending, var failed else { return nil }
        failed.started = .now
        pending = failed
        self.failed = nil
        return failed
    }
}
