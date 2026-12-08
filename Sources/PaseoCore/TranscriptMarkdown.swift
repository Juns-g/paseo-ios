// Adapted from monocode-native/crates/mobile-link/src/transcript.rs (Markdown, parse_blocks,
// append) (MIT, Copyright (c) 2026 Nick). pulldown-cmark events become a walk over the
// cmark-gfm tree; row ids and the incremental re-parse of the last two blocks are kept.
import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// One styled run of inline text.
public struct TranscriptRun: Hashable, Sendable {
    public var text: String
    public var bold = false
    public var italic = false
    public var code = false
    public var strike = false
    public var link: String?

    public init(text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, strike: Bool = false, link: String? = nil) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.code = code
        self.strike = strike
        self.link = link
    }

    func sameStyle(as other: TranscriptRun) -> Bool {
        bold == other.bold && italic == other.italic && code == other.code && strike == other.strike && link == other.link
    }
}

/// Spacing and nesting the row layout reads; mirrors the Rust `presentation` object.
public struct TranscriptPresentation: Hashable, Sendable {
    public var top: Double = 0
    public var bottom: Double = 0
    public var gap: Double = 0
    public var listDepth = 0
    public var quoteDepth = 0
    public var quoteFirst = false
    public var marker: String?
    /// Rows sharing a horizontally scrolling surface (code fence, table).
    public var group: String?
    public var columns = 0
    public var header = false
    public var first = true
    public var last = true
    public var muted = false
    /// Inside an opened work block: a rail runs down the left.
    public var foldRail = false
    public var foldBranch = false
    public var foldTail = false
    public var stepLast = false

    public init() {}
}

/// One measured, drawable line of the transcript. Ids survive appends, so only
/// changed rows are measured again.
public struct TranscriptRow: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        // Markdown
        case text, heading, list, quote, code, table, rule, image
        // Conversation
        case user, fold, step, errorStep, notice, error, footer, live
    }

    public var id: String
    public var kind: Kind
    public var runs: [TranscriptRun]
    public var level = 0
    public var cells: [[TranscriptRun]] = []
    public var presentation = TranscriptPresentation()
    public var action: TranscriptAction = .none
    /// The timeline row this was drawn from, for selecting its whole text.
    public var source: String?
    /// `.image` rows: what to draw and how far it has loaded.
    public var image: TranscriptImage?
    /// The first row of a code (or display-math) block: the whole block's text, for its copy button.
    public var copyText: String?

    public init(id: String, kind: Kind, text: String = "") {
        self.id = id
        self.kind = kind
        runs = text.isEmpty ? [] : [TranscriptRun(text: text)]
    }

    public var plainText: String { runs.map(\.text).joined() }
}

/// The incremental Markdown of one message: top-level blocks with their source ranges.
public struct TranscriptMarkdown: Sendable {
    struct Block: Sendable, Equatable {
        var start: Int
        var end: Int
        var rows: [TranscriptRow]
    }

    private(set) var source: [UInt8] = []
    private(set) var blocks: [Block] = []

    public init() {}

    public var rows: [TranscriptRow] { blocks.flatMap(\.rows) }

    /// Re-parses only the tail when `text` extends the previous source. Two top-level blocks
    /// can merge (setext headings, adjacent lists) and reference definitions resolve links
    /// anywhere, so those, replacements and truncations take a complete parse.
    public mutating func update(id: String, text: String) {
        // A lone CR is a line break to cmark but not to the line table below.
        let text = text.contains("\r") ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : text
        let bytes = Array(text.utf8)
        if bytes == source { return }
        let extends = bytes.count >= source.count && bytes[..<source.count].elementsEqual(source) && !text.contains("]:")
        var keep = extends ? max(0, blocks.count - 2) : 0
        // Blocks sharing a start (a table and the paragraph split off it) are re-parsed together.
        while keep > 0, blocks.indices.contains(keep), blocks[keep - 1].start >= blocks[keep].start { keep -= 1 }
        let start = blocks.indices.contains(keep) ? blocks[keep].start : 0
        blocks.removeSubrange(keep...)
        blocks.append(contentsOf: Self.parseBlocks(id: id, bytes: bytes, from: start))
        source = bytes
        // Only the message's first row sits flush; a re-parse from a later offset can't tell.
        if !blocks.isEmpty, !blocks[0].rows.isEmpty { blocks[0].rows[0].presentation.gap = 0 }
        // Ids must be unique within the message; kept blocks come first, so theirs never change.
        var seen = Set<String>()
        for b in blocks.indices {
            for r in blocks[b].rows.indices {
                var rowID = blocks[b].rows[r].id
                var n = 1
                while !seen.insert(rowID).inserted {
                    n += 1
                    rowID = "\(blocks[b].rows[r].id)~\(n)"
                }
                blocks[b].rows[r].id = rowID
            }
        }
    }

    // MARK: Parsing

    static func parseBlocks(id: String, bytes: [UInt8], from offset: Int) -> [Block] {
        let slice = Array(bytes[offset...])
        guard !slice.isEmpty else { return [] }
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return [] }
        defer { cmark_parser_free(parser) }
        for name in ["strikethrough", "table", "tasklist", "autolink"] {
            if let ext = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, ext) }
        }
        slice.withUnsafeBufferPointer { buffer in
            buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                cmark_parser_feed(parser, $0, buffer.count)
            }
        }
        guard let document = cmark_parser_finish(parser) else { return [] }
        defer { cmark_node_free(document) }

        var lineStarts = [0]
        for (index, byte) in slice.enumerated() where byte == 10 { lineStarts.append(index + 1) }
        func position(line: Int32, column: Int32) -> Int {
            let line = Int(max(1, line)) - 1
            guard line < lineStarts.count else { return slice.count }
            return min(slice.count, lineStarts[line] + max(0, Int(column) - 1))
        }

        var walker = Walker(id: id, offset: offset)
        var blocks: [Block] = []
        var node = cmark_node_first_child(document)
        var previousEnd = offset
        while let current = node {
            // cmark-gfm's table extension splits a paragraph off the table without a source
            // position; it starts no later than where the previous block ended.
            let positioned = cmark_node_get_start_line(current) > 0
            let start = positioned
                ? offset + position(line: cmark_node_get_start_line(current), column: cmark_node_get_start_column(current))
                : previousEnd
            let end = positioned
                ? offset + position(line: cmark_node_get_end_line(current), column: cmark_node_get_end_column(current) + 1)
                : start
            walker.rows = []
            walker.visit(current, start: start, position: position)
            walker.flush()
            if !walker.rows.isEmpty { blocks.append(Block(start: start, end: end, rows: walker.rows)) }
            previousEnd = max(previousEnd, end)
            node = cmark_node_next(current)
        }
        // Rows keep block boundaries without turning a whole block into one view, so long
        // code fences and tables stay virtualised vertically.
        for blockIndex in blocks.indices {
            var rows = blocks[blockIndex].rows
            for index in rows.indices {
                let group = rows[index].presentation.group
                let first = group == nil || index == 0 || rows[index - 1].presentation.group != group
                let last = group == nil || index + 1 == rows.count || rows[index + 1].presentation.group != group
                let nested = index > 0 && rows[index].presentation.listDepth > rows[index - 1].presentation.listDepth
                rows[index].presentation.first = first
                rows[index].presentation.last = last
                rows[index].presentation.gap =
                    index == 0 ? (blockIndex == 0 && offset == 0 ? 0 : 12)
                    : !first ? 0
                    : rows[index].kind == .list && !nested ? 6 : 12
                if rows[index].presentation.quoteDepth > 0 { rows[index].presentation.quoteFirst = index == 0 }
            }
            blocks[blockIndex].rows = rows
        }
        return blocks
    }

    /// Walks one top-level block, producing rows the way the Rust event loop does.
    private struct Walker {
        let id: String
        let offset: Int
        var rows: [TranscriptRow] = []
        var current: TranscriptRow?
        var style = TranscriptRun(text: "")
        var lists: [Int?] = []
        var quote = 0
        var tableGroup = ""
        var tableColumns = 0
        /// After an image splits a paragraph, the text that follows starts this row.
        var continuation: (kind: TranscriptRow.Kind, id: String)?

        init(id: String, offset: Int) {
            self.id = id
            self.offset = offset
        }

        mutating func flush() {
            if var row = current {
                if row.kind != .code { row.runs = InlineRepair.apply(row.runs) }
                rows.append(row)
            }
            current = nil
            continuation = nil
        }

        mutating func append(_ text: String, style: TranscriptRun) {
            var text = text
            if current == nil, let next = continuation {
                // Text after an image starts at its first word; a line break or space alone starts no row.
                text = String(text.drop { $0.isWhitespace })
                guard !text.isEmpty else { return }
                begin(next.kind, rowID: next.id)
                continuation = nil
            }
            guard current != nil, !text.isEmpty else { return }
            var run = style
            run.text = text
            if let last = current!.runs.last, last.sameStyle(as: run) {
                current!.runs[current!.runs.count - 1].text += text
            } else {
                current!.runs.append(run)
            }
        }

        mutating func begin(_ kind: TranscriptRow.Kind, rowID: String) {
            var row = TranscriptRow(id: rowID, kind: kind)
            row.presentation.listDepth = lists.count
            row.presentation.quoteDepth = quote
            current = row
        }

        mutating func visit(_ node: UnsafeMutablePointer<cmark_node>, start: Int, position: (Int32, Int32) -> Int) {
            let type = String(cString: cmark_node_get_type_string(node))
            let at = cmark_node_get_start_line(node) == 0 ? start : offset + position(cmark_node_get_start_line(node), cmark_node_get_start_column(node))
            let rowID = "\(id):\(at)"
            func children(_ walker: inout Walker) {
                var child = cmark_node_first_child(node)
                while let next = child {
                    walker.visit(next, start: start, position: position)
                    child = cmark_node_next(next)
                }
            }
            switch type {
            case "list":
                lists.append(cmark_node_get_list_type(node) == CMARK_ORDERED_LIST ? Int(cmark_node_get_list_start(node)) : nil)
                children(&self)
                lists.removeLast()
            case "block_quote":
                quote += 1
                children(&self)
                quote -= 1
            case "item", "tasklist":
                flush()
                let marker: String
                if let number = lists.last ?? nil {
                    marker = "\(number)."
                    lists[lists.count - 1] = number + 1
                } else {
                    marker = "•"
                }
                begin(.list, rowID: rowID)
                current!.presentation.marker = marker
                if type == "tasklist" {
                    append(cmark_gfm_extensions_get_tasklist_item_checked(node) ? "☑ " : "☐ ", style: style)
                }
                children(&self)
                flush()
            case "paragraph":
                // `$$ … $$` on its own: the formula's source as a monospaced block (no math renderer).
                if current == nil, quote == 0, lists.isEmpty, let math = InlineRepair.displayMath(Self.plain(node)) {
                    code(math, group: "\(id):\(at):math", rowID: rowID)
                    return
                }
                // The first paragraph of a list item continues the item's row.
                if current == nil { begin(quote > 0 ? .quote : .text, rowID: rowID) }
                children(&self)
                flush()
            case "heading":
                flush()
                begin(.heading, rowID: rowID)
                current!.level = Int(cmark_node_get_heading_level(node))
                children(&self)
                flush()
            case "code_block":
                flush()
                // Bound the size of a drawable row even for a huge fence; line ids stay stable
                // as the fence streams.
                let literal = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
                code(literal, group: "\(id):\(at):code", rowID: rowID)
            case "html_block":
                flush()
                begin(quote > 0 ? .quote : .text, rowID: rowID)
                let literal = cmark_node_get_literal(node).map { String(cString: $0) } ?? ""
                append(literal.trimmingCharacters(in: .newlines), style: style)
                flush()
            case "thematic_break":
                flush()
                rows.append(TranscriptRow(id: rowID, kind: .rule))
            case "table":
                flush()
                tableGroup = "\(id):\(at):table"
                tableColumns = Int(cmark_gfm_extensions_get_table_columns(node))
                children(&self)
            case "table_header", "table_row":
                flush()
                begin(.table, rowID: rowID)
                current!.presentation.group = tableGroup
                current!.presentation.columns = tableColumns
                current!.presentation.header = type == "table_header"
                children(&self)
                flush()
            case "table_cell":
                children(&self)
                if current != nil {
                    current!.cells.append(current!.runs)
                    current!.runs = []
                }
            case "text":
                append(cmark_node_get_literal(node).map { String(cString: $0) } ?? "", style: style)
            case "code":
                var inline = style
                inline.code = true
                append(cmark_node_get_literal(node).map { String(cString: $0) } ?? "", style: inline)
            case "html_inline":
                append(cmark_node_get_literal(node).map { String(cString: $0) } ?? "", style: style)
            case "softbreak", "linebreak":
                append("\n", style: style)
            case "image":
                image(node, rowID: rowID)
            case "strong", "emph", "strikethrough", "link":
                let saved = style
                switch type {
                case "strong": style.bold = true
                case "emph": style.italic = true
                case "strikethrough": style.strike = true
                default: style.link = cmark_node_get_url(node).map { String(cString: $0) }
                }
                children(&self)
                style = saved
            default:
                children(&self)
            }
        }

        /// An image in running text gets a row of its own: the text before it ends its row (a list
        /// item's marker row stays), the image follows, and the text after it starts a new row.
        /// Headings and table cells keep one line, so there it stays a short text stand-in.
        /// One row per line in a shared horizontally scrolling group; the first row carries the whole text.
        mutating func code(_ literal: String, group: String, rowID: String) {
            var lines = literal.components(separatedBy: "\n")
            if lines.count > 1, lines.last == "" { lines.removeLast() }
            for (index, line) in lines.enumerated() {
                begin(.code, rowID: index == 0 ? rowID : "\(group):line\(index)")
                current!.presentation.group = group
                if index == 0 { current!.copyText = lines.joined(separator: "\n") }
                append(line, style: TranscriptRun(text: ""))
                flush()
            }
        }

        /// A paragraph's text with its inline markup dropped (for spotting `$$ … $$`).
        static func plain(_ node: UnsafeMutablePointer<cmark_node>) -> String {
            var text = ""
            var child = cmark_node_first_child(node)
            while let current = child {
                switch String(cString: cmark_node_get_type_string(current)) {
                case "text", "code", "html_inline": text += cmark_node_get_literal(current).map { String(cString: $0) } ?? ""
                case "softbreak", "linebreak": text += "\n"
                case "emph": text += "*" + plain(current) + "*"
                case "strong": text += "**" + plain(current) + "**"
                default: text += plain(current)
                }
                child = cmark_node_next(current)
            }
            return text
        }

        mutating func image(_ node: UnsafeMutablePointer<cmark_node>, rowID: String) {
            let source = cmark_node_get_url(node).map { String(cString: $0) } ?? ""
            let alt = Self.literal(node)
            let kind = current?.kind ?? continuation?.kind
            guard let kind, [.text, .quote, .list].contains(kind) else {
                append("🖼 " + (alt.isEmpty ? ImageSource.fileName(source) : alt), style: style)
                return
            }
            let resume = (kind: kind == .list ? TranscriptRow.Kind.text : kind, id: "\(rowID):tail")
            if var row = current {
                // The line break before the image isn't a line of its own.
                while let last = row.runs.last, last.text.hasSuffix("\n") || last.text.hasSuffix(" ") {
                    row.runs[row.runs.count - 1].text = String(last.text.dropLast())
                    if row.runs[row.runs.count - 1].text.isEmpty { row.runs.removeLast() }
                }
                if row.presentation.marker != nil || !row.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    rows.append(row)
                }
                current = nil
            }
            var row = TranscriptRow(id: "\(rowID):img", kind: .image)
            row.presentation.listDepth = lists.count
            row.presentation.quoteDepth = quote
            row.image = TranscriptImage(source: source, alt: alt)
            rows.append(row)
            continuation = resume
        }

        /// An image's alt text: the literal text of its children.
        static func literal(_ node: UnsafeMutablePointer<cmark_node>) -> String {
            var text = ""
            var child = cmark_node_first_child(node)
            while let next = child {
                text += cmark_node_get_literal(next).map { String(cString: $0) } ?? literal(next)
                child = cmark_node_next(next)
            }
            return text
        }
    }
}
