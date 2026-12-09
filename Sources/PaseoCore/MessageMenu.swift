import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// What `agent.rewind.request` can undo (official app: `RewindMode`).
public enum RewindMode: String, CaseIterable, Sendable {
    case conversation, files, both

    public var title: String {
        switch self {
        case .conversation: "回退对话"
        case .files: "回退文件"
        case .both: "回退对话和文件"
        }
    }

    /// What the confirmation says will happen.
    public var consequence: String {
        switch self {
        case .conversation: "这条消息及之后的对话会被删除，智能体会忘记这些内容。文件不变。"
        case .files: "这条消息之后智能体对文件的改动会被撤销。对话不变。"
        case .both: "这条消息及之后的对话会被删除，之后的文件改动也会被撤销。"
        }
    }

    /// As the official app's `shouldRestoreComposerForRewindMode`: the prompt comes back to the composer
    /// when the conversation itself was rewound.
    public var restoresComposer: Bool { self != .files }
}

/// Text handed to a conversation's composer.
public struct ComposerFill: Equatable, Sendable {
    public enum Reason: Sendable { case edit, rewind }

    public let id = UUID()
    public var text: String
    public var reason: Reason

    public init(text: String, reason: Reason) {
        self.text = text
        self.reason = reason
    }

    /// The composer's text after applying this. 编辑后重发 never throws away what was typed: an empty
    /// composer takes the message, otherwise the message follows on a new paragraph. A rewind restores
    /// only into an empty composer (official app: `restoreComposerTextIfEmpty`).
    public func apply(to current: String) -> String {
        let typed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty { return text }
        switch reason {
        case .edit: return current == text || current.hasSuffix("\n\n" + text) ? current : current + "\n\n" + text
        case .rewind: return current
        }
    }
}

/// A fenced or indented code block of a Markdown message.
public struct MessageCodeBlock: Equatable, Sendable {
    public var language: String?
    public var code: String

    /// The 复制代码 submenu's line: the language and the block's first non-empty line.
    public var title: String {
        let first = code.split(separator: "\n", omittingEmptySubsequences: true).first
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        let line = first.count > 40 ? String(first.prefix(40)) + "…" : first
        switch (language, line.isEmpty) {
        case (let language?, false): return "\(language) · \(line)"
        case (let language?, true): return language
        case (nil, false): return line
        case (nil, true): return "代码"
        }
    }
}

/// Plain text and code blocks of a Markdown message, through cmark-gfm (as the transcript parses it).
public enum MessageText {
    /// The message as plain text: Markdown syntax gone, paragraphs and list items kept as lines.
    public static func plain(_ markdown: String) -> String {
        withDocument(markdown) { document in
            guard let rendered = cmark_render_plaintext(document, CMARK_OPT_DEFAULT, 0) else { return markdown }
            defer { free(rendered) }
            return String(cString: rendered).trimmingCharacters(in: .whitespacesAndNewlines)
        } ?? markdown
    }

    public static func codeBlocks(_ markdown: String) -> [MessageCodeBlock] {
        withDocument(markdown) { document in
            var blocks: [MessageCodeBlock] = []
            guard let iterator = cmark_iter_new(document) else { return blocks }
            defer { cmark_iter_free(iterator) }
            while true {
                let event = cmark_iter_next(iterator)
                if event == CMARK_EVENT_DONE { break }
                guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator),
                      cmark_node_get_type(node) == CMARK_NODE_CODE_BLOCK else { continue }
                var code = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
                if code.hasSuffix("\n") { code.removeLast() }
                let info = cmark_node_get_fence_info(node).map { String(cString: $0) } ?? ""
                let language = info.split(separator: " ").first.map(String.init)
                blocks.append(MessageCodeBlock(language: language?.isEmpty == false ? language : nil, code: code))
            }
            return blocks
        } ?? []
    }

    private static func withDocument<T>(_ markdown: String, _ body: (UnsafeMutablePointer<cmark_node>) -> T) -> T? {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
        defer { cmark_parser_free(parser) }
        for name in ["strikethrough", "table", "tasklist", "autolink"] {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        let bytes = Array(markdown.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            base.withMemoryRebound(to: CChar.self, capacity: buffer.count) { cmark_parser_feed(parser, $0, buffer.count) }
        }
        guard let document = cmark_parser_finish(parser) else { return nil }
        defer { cmark_node_free(document) }
        return body(document)
    }
}

/// The long-press menu of a transcript message, by what was pressed.
public enum MessageMenu {
    public enum Subject: Equatable, Sendable {
        /// The user's prompt; `messageId` names it for a rewind.
        case user(messageId: String?)
        /// An assistant reply (Markdown).
        case assistant
        /// A tool call, a thought, a task list.
        case work
        /// An error or a notice line.
        case line
        /// A picture inside a reply.
        case image
    }

    public enum Item: Equatable, Sendable {
        case copy
        case copyMarkdown
        case copyCode([MessageCodeBlock])
        case selectText
        case editResend
        case rewind([RewindMode])
        case share
        case copyImage
        case saveImage
        case shareImage
    }

    /// What a transcript row is about: its own kind (an image, a fold) and its timeline row's.
    /// Nil for rows with nothing to act on (folds, footers, the live line, rules).
    public static func subject(rowKind: TranscriptRow.Kind, timelineKind: TimelineRow.Kind?, messageId: String?) -> Subject? {
        switch rowKind {
        case .image: return .image
        case .fold, .footer, .live, .rule: return nil
        default: break
        }
        switch timelineKind {
        case .user?: return .user(messageId: messageId)
        case .assistant?: return .assistant
        case .reasoning?, .tool?, .todo?: return .work
        case .error?, .notice?: return .line
        case nil: return nil
        }
    }

    /// - `rewindModes`: what the agent's provider reports (`AgentSummary.rewindModes`).
    /// - `canEdit`: the conversation takes messages here (a live, writable session).
    public static func items(for subject: Subject, text: String, rewindModes: [String], canEdit: Bool) -> [Item] {
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch subject {
        case .image:
            return [.copyImage, .saveImage, .shareImage]
        case .user(let messageId):
            guard hasText else { return [] }
            var items: [Item] = [.copy, .selectText]
            if canEdit { items.append(.editResend) }
            // Official app: `isRewindableMessage` (a message id and some text) plus the provider's modes.
            let modes = RewindMode.allCases.filter { rewindModes.contains($0.rawValue) }
            if canEdit, let messageId, !messageId.isEmpty, !modes.isEmpty { items.append(.rewind(modes)) }
            items.append(.share)
            return items
        case .assistant:
            guard hasText else { return [] }
            var items: [Item] = [.copy, .copyMarkdown]
            let blocks = MessageText.codeBlocks(text)
            if !blocks.isEmpty { items.append(.copyCode(blocks)) }
            items += [.selectText, .share]
            return items
        case .work, .line:
            return hasText ? [.copy, .selectText] : []
        }
    }
}
