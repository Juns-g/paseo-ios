// Adapted from monocode/mobile/modules/monocode-link/ios/TranscriptPresentation.swift
// (MIT, Copyright (c) 2026 Nick). Rows come from PaseoCore's TranscriptProjector instead of
// JSON; colours are resolved system colours so the thread keeps this app's look
// (accent user bubbles, unbubbled Markdown replies, quiet work lines).
import CoreText
import PaseoCore
import UIKit

/// Everything a row's measurement depends on. A change re-measures every row.
struct TranscriptStyle: Equatable, @unchecked Sendable {
    var width: CGFloat = 0
    /// Conversation text size / 16 (Monocode's base size).
    var scale: CGFloat = 17.0 / 16
    var pixelRatio: CGFloat = 3
    var dark = false
    var content = UIColor.label
    var muted = UIColor.secondaryLabel
    var faint = UIColor.tertiaryLabel
    var accent = UIColor.systemBlue
    var bubble = UIColor.systemBlue
    var bubbleText = UIColor.white
    var surface = UIColor.systemBackground
    var stroke = UIColor.separator
    var error = UIColor.systemRed
    var rail = UIColor.separator

    /// CoreText rounds fixed line heights up to whole points, so a fractional
    /// Dynamic Type scale must be rounded the same way before measuring.
    func line(_ value: CGFloat) -> CGFloat { ceil(value * scale - 0.001) }

    init() {}

    /// Resolves the system colours once for `dark`, so the worker never touches traits.
    init(width: CGFloat, fontSize: CGFloat, dark: Bool, accent: UIColor, pixelRatio: CGFloat) {
        let pixelRatio = max(1, pixelRatio)
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        func resolve(_ color: UIColor) -> UIColor { color.resolvedColor(with: traits) }
        self.width = width
        scale = fontSize / 16
        self.pixelRatio = pixelRatio
        self.dark = dark
        content = resolve(.label)
        muted = resolve(.secondaryLabel)
        faint = resolve(.tertiaryLabel)
        self.accent = resolve(accent)
        bubble = resolve(accent)
        bubbleText = .white
        surface = resolve(.systemBackground)
        stroke = resolve(.separator)
        error = resolve(.systemRed)
        rail = resolve(.separator)
    }
}

struct TranscriptFragment {
    let text: NSAttributedString
    let rect: CGRect
    var maxLines = 0
}

struct TranscriptSurface {
    let rect: CGRect
    let color: UIColor
    let radius: CGFloat
    var border: UIColor? = nil
}

struct TranscriptMark {
    let rect: CGRect
    let image: UIImage?
    let tint: UIColor
}

/// What a tap inside `rect` does.
enum TranscriptTap {
    case toggle(String)
    case error(String)
    case copy(String)
    case metrics(TranscriptAction.Footer)
    case link(URL)
    /// An image row: open it full screen, or try again after a failure. Carries its source as written.
    case image(String)
}

struct TranscriptHit {
    let rect: CGRect
    let action: TranscriptTap
    let label: String
}

/// Text drawn by a UILabel so it can shimmer, tick a timer or spin.
struct TranscriptLiveLabel {
    let rect: CGRect
    let text: String
    let font: UIFont
    let color: UIColor
    let shimmer: Bool
    let duration: Double
    /// Milliseconds since 1970; the label appends the elapsed time every second.
    var since: Double?
    var detail: String?
    var spinnerRect: CGRect?
}

enum TranscriptSymbols {
    /// SF Symbols, drawn as templates and tinted per mark.
    static func image(_ name: String, size: CGFloat, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: weight))?
            .withRenderingMode(.alwaysTemplate)
    }
}

enum TranscriptTypography {
    static func runs(
        _ runs: [TranscriptRun], style: TranscriptStyle, size: CGFloat, line: CGFloat,
        color: UIColor, bold: Bool = false, mono: Bool = false, secondary: UIColor? = nil
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = style.line(line)
        paragraph.maximumLineHeight = style.line(line)
        paragraph.lineBreakMode = mono ? .byClipping : .byWordWrapping
        for run in runs {
            let weight: UIFont.Weight = bold || run.bold ? .semibold : .regular
            let pointSize = (run.code && !mono ? size - 1.5 : size) * style.scale
            var font = mono || run.code
                ? UIFont.monospacedSystemFont(ofSize: pointSize, weight: weight)
                : UIFont.systemFont(ofSize: pointSize, weight: weight)
            if run.italic, let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                font = UIFont(descriptor: descriptor, size: pointSize)
            }
            // Step rows: the bold title in the row colour, the rest in `secondary`.
            let tint = secondary.map { run.bold ? color : $0 } ?? color
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: tint, .paragraphStyle: paragraph]
            if run.strike {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.foregroundColor] = style.muted
            }
            if let link = run.link {
                attributes[.link] = link
                attributes[.foregroundColor] = style.accent
            } else if run.code && !mono {
                attributes[.backgroundColor] = style.content.withAlphaComponent(0.07)
            }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return result
    }

    static func measure(_ text: NSAttributedString, width: CGFloat, line: CGFloat) -> CGSize {
        let measured = CTFramesetterSuggestFrameSizeWithConstraints(
            CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: text.length), nil,
            CGSize(width: max(1, width), height: .greatestFiniteMagnitude), nil)
        return CGSize(width: min(width, ceil(measured.width)), height: max(line, ceil((measured.height - 0.1) / line) * line))
    }

    static func clock(_ at: Double) -> String {
        let date = Date(timeIntervalSince1970: at / 1000)
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if Calendar.current.isDateInToday(date) { return time }
        return CompactTime.string(for: date) + " " + time
    }

    /// "正在运行 git status · 3 个工具 · 38秒".
    static func live(_ label: TranscriptLiveLabel, now: Double = Date().timeIntervalSince1970 * 1000) -> String {
        let elapsed = label.since.map { CompactTime.duration(max(0, now - $0) / 1000) }
        return [label.text, label.detail, elapsed].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Immutable once constructed on the worker. Scrolling only positions measured rows.
final class TranscriptRowModel: @unchecked Sendable {
    let id: String
    /// The timeline row behind this one (for selecting its text).
    let source: String?
    let kind: TranscriptRow.Kind
    let action: TranscriptAction
    let presentation: TranscriptPresentation
    let style: TranscriptStyle
    private(set) var text = NSAttributedString(string: "")
    private(set) var fragments: [TranscriptFragment] = []
    private(set) var surfaces: [TranscriptSurface] = []
    private(set) var marks: [TranscriptMark] = []
    private(set) var hits: [TranscriptHit] = []
    private(set) var liveLabel: TranscriptLiveLabel?
    private(set) var height: CGFloat = 0
    private(set) var cardRect = CGRect.zero
    private(set) var horizontalRect = CGRect.zero
    private(set) var horizontalWidth: CGFloat = 0
    /// The fold chevron's frame and whether it points down.
    private(set) var chevron: (rect: CGRect, open: Bool)?
    /// `.image` rows: the picture (or its placeholder) and where it sits.
    private(set) var image: TranscriptImage?
    private(set) var imageRect = CGRect.zero
    var group: String? { presentation.group }
    var isFirst: Bool { presentation.first }
    var isLast: Bool { presentation.last }
    var folded: Bool { presentation.foldRail }
    var contentColor: UIColor { style.content }

    private func string(_ value: String, size: CGFloat, line: CGFloat, color: UIColor, bold: Bool = false, medium: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: TranscriptTypography.runs(
            [TranscriptRun(text: value)], style: style, size: size, line: line, color: color, bold: bold))
        if medium {
            result.addAttribute(.font, value: UIFont.systemFont(ofSize: size * style.scale, weight: .medium),
                                range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    private func add(_ value: NSAttributedString, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, lines: Int = 0) {
        fragments.append(TranscriptFragment(text: value, rect: CGRect(x: x, y: y, width: max(1, width), height: height), maxLines: lines))
    }

    private func mark(_ name: String, x: CGFloat, y: CGFloat, size: CGFloat, tint: UIColor? = nil, alpha: CGFloat = 0.5) {
        marks.append(TranscriptMark(rect: CGRect(x: x, y: y, width: size, height: size),
                                    image: TranscriptSymbols.image(name, size: size * 0.8),
                                    tint: tint ?? contentColor.withAlphaComponent(alpha)))
    }

    init(_ row: TranscriptRow, style: TranscriptStyle) {
        id = row.id
        source = row.source
        kind = row.kind
        action = row.action
        presentation = row.presentation
        self.style = style
        let s = style.scale
        let p = row.presentation
        let plain = row.plainText
        let top = CGFloat(p.top)
        let bottom = CGFloat(p.bottom)
        let base: CGFloat = folded ? 42 : 20
        let available = max(1, style.width - base - 20)
        let hairline: CGFloat = 1 / style.pixelRatio
        switch kind {
        case .user:
            let expanded: Bool = if case .user(let user) = action { user.expanded } else { false }
            let maxWidth = max(1, style.width - 76 - 28)
            let line = style.line(24)
            let body = string(plain, size: 16, line: 24, color: style.bubbleText)
            let measured = TranscriptTypography.measure(body, width: maxWidth, line: line)
            let expandable = measured.height > 8 * line + 0.5
            let shownHeight = expandable && !expanded ? 8 * line : measured.height
            let more = string(expanded ? "收起" : "展开全文", size: 14, line: 18, color: style.accent)
            let moreSize = TranscriptTypography.measure(more, width: maxWidth, line: style.line(18))
            let textWidth = max(1, measured.width)
            let inset: CGFloat = 14
            let y: CGFloat = 10
            let x = style.width - 20 - textWidth - inset
            var cursor = y + 9
            add(body, x: x, y: cursor, width: textWidth, height: shownHeight, lines: expandable && !expanded ? 8 : 0)
            cursor += shownHeight + 9
            cardRect = CGRect(x: x - inset, y: y, width: textWidth + inset * 2, height: cursor - y)
            surfaces.append(TranscriptSurface(rect: cardRect, color: style.bubble,
                                              radius: measured.height <= line + 0.5 ? min(20, cardRect.height / 2) : 18))
            if expandable {
                cursor += 4
                let rect = CGRect(x: style.width - 28 - moreSize.width, y: cursor, width: moreSize.width, height: moreSize.height)
                add(more, x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
                hits.append(TranscriptHit(rect: rect.insetBy(dx: -10, dy: -6), action: .toggle(id), label: expanded ? "收起" : "展开全文"))
                cursor += moreSize.height
            }
            if case .user(let user) = action, user.at > 0 {
                let time = string(TranscriptTypography.clock(user.at), size: 12, line: 15, color: contentColor.withAlphaComponent(0.4))
                let size = TranscriptTypography.measure(time, width: available, line: style.line(15))
                add(time, x: style.width - 28 - size.width, y: cursor + 4, width: size.width, height: size.height)
                cursor += 4 + size.height
            }
            height = cursor + 14
        case .fold:
            guard case .fold(let fold) = action else { break }
            let line = style.line(22)
            let color = fold.failed ? style.error.withAlphaComponent(0.85) : contentColor.withAlphaComponent(0.5)
            var x: CGFloat = 20
            if fold.live {
                // The braille spinner on the shared clock, in the accent colour.
                liveLabel = TranscriptLiveLabel(
                    rect: CGRect(x: x + 22, y: 6, width: max(1, style.width - x - 22 - 20), height: line),
                    text: fold.label, font: .systemFont(ofSize: 15 * s), color: contentColor.withAlphaComponent(0.55),
                    shimmer: true, duration: 1.6, since: fold.since, detail: fold.detail,
                    spinnerRect: CGRect(x: x, y: 6, width: 16, height: line))
            } else {
                mark(fold.open ? "chevron.down" : (fold.failed ? "exclamationmark.circle" : fold.stopped ? "stop.circle" : "sparkle"),
                     x: x, y: 6 + (line - 16) / 2, size: 16, tint: fold.failed ? color : nil, alpha: 0.45)
                x += 22
                let value = string(fold.label, size: 15, line: 22, color: color)
                add(value, x: x, y: 6, width: max(1, style.width - x - 20), height: line, lines: 1)
            }
            height = 12 + line
            if fold.expandable {
                hits.append(TranscriptHit(rect: CGRect(x: 12, y: 0, width: style.width - 24, height: height),
                                          action: .toggle(fold.id), label: fold.open ? "收起过程" : "展开过程"))
            }
        case .step, .errorStep:
            guard case .step(let step) = action else { break }
            let x = base + 22
            let failed = kind == .errorStep
            let color = failed ? style.error.withAlphaComponent(0.85) : contentColor.withAlphaComponent(0.6)
            let value = TranscriptTypography.runs(row.runs, style: style, size: 14, line: 20, color: color,
                                                  secondary: failed ? nil : contentColor.withAlphaComponent(0.42))
            let line = style.line(20)
            mark(step.icon, x: base, y: top + 4 + (line - 16) / 2, size: 16, tint: failed ? color : nil, alpha: 0.42)
            let size = TranscriptTypography.measure(value, width: style.width - x - 20 - (step.expandable ? 18 : 0), line: line)
            let textHeight = min(size.height, line * 2)
            add(value, x: x, y: top + 4, width: style.width - x - 20 - (step.expandable ? 18 : 0), height: textHeight, lines: 2)
            height = top + 8 + textHeight + bottom
            if step.expandable {
                chevron = (CGRect(x: style.width - 20 - 12, y: top + 4 + (line - 12) / 2, width: 12, height: 12), step.open)
                hits.append(TranscriptHit(rect: CGRect(x: base, y: top, width: available, height: height - bottom),
                                          action: .toggle(step.id), label: plain))
            }
        case .notice:
            let value = string(plain, size: 13, line: 18, color: contentColor.withAlphaComponent(0.5))
            let x = base + CGFloat(p.listDepth) * 22
            let width = max(1, style.width - x - 20)
            let size = TranscriptTypography.measure(value, width: width, line: style.line(18))
            add(value, x: x, y: top + 6, width: width, height: size.height)
            height = top + size.height + 12 + bottom
        case .error:
            let info = SessionError.classify(plain)
            let title = string(info.title, size: 15, line: 20, color: contentColor.withAlphaComponent(0.8), medium: true)
            let hint = string("查看详情", size: 12, line: 17, color: style.faint)
            let textWidth = max(1, style.width - 126)
            let titleHeight = style.line(20)
            let bodyHeight = titleHeight + style.line(17)
            let h = max(60, bodyHeight + 24)
            let rect = CGRect(x: 20, y: 8, width: style.width - 40, height: h)
            cardRect = rect
            surfaces.append(TranscriptSurface(rect: rect, color: contentColor.withAlphaComponent(0.05), radius: 16, border: style.stroke))
            mark(info.kind == .auth ? "lock" : "exclamationmark.bubble", x: 34, y: rect.midY - 10, size: 20, tint: style.error.withAlphaComponent(0.8))
            add(title, x: 64, y: rect.midY - bodyHeight / 2, width: textWidth, height: titleHeight, lines: 1)
            add(hint, x: 64, y: rect.midY - bodyHeight / 2 + titleHeight, width: textWidth, height: style.line(17), lines: 1)
            mark("chevron.right", x: rect.maxX - 30, y: rect.midY - 8, size: 16, tint: style.faint)
            hits.append(TranscriptHit(rect: rect, action: .error(plain), label: info.title + "。查看详情"))
            height = h + 16
        case .footer:
            guard case .footer(let footer) = action else { break }
            var x: CGFloat = 16
            mark("square.on.square", x: x + 4, y: 8, size: 16, alpha: 0.4)
            hits.append(TranscriptHit(rect: CGRect(x: x, y: 4, width: 24, height: 24), action: .copy(footer.copyText), label: "复制回复"))
            x += 28
            mark("chart.bar.xaxis", x: x + 4, y: 8, size: 16, alpha: 0.4)
            hits.append(TranscriptHit(rect: CGRect(x: x, y: 4, width: 24, height: 24), action: .metrics(footer), label: "本轮详情"))
            x += 28
            let dot = CGRect(x: x + 6, y: 14.5, width: 3, height: 3)
            surfaces.append(TranscriptSurface(rect: dot, color: contentColor.withAlphaComponent(0.25), radius: 1.5))
            x = dot.maxX + 10
            add(string(TranscriptTypography.clock(footer.completedAt), size: 13, line: 18, color: contentColor.withAlphaComponent(0.35)),
                x: x, y: 7, width: style.width - x - 20, height: style.line(18), lines: 1)
            height = 4 + max(24, style.line(18)) + 14
        case .live:
            guard case .live(let live) = action else { break }
            let line = style.line(22)
            liveLabel = TranscriptLiveLabel(
                rect: CGRect(x: 42, y: 6, width: max(1, style.width - 62), height: line),
                text: live.label, font: .systemFont(ofSize: 15 * s), color: contentColor.withAlphaComponent(0.55),
                shimmer: true, duration: 1.6, since: live.since, detail: nil,
                spinnerRect: CGRect(x: 20, y: 6, width: 16, height: line))
            height = 12 + line + 8
        case .image:
            guard let picture = row.image else { break }
            image = picture
            let x = base + CGFloat(p.listDepth) * 22 + CGFloat(p.quoteDepth) * 14
            let width = max(1, style.width - x - 20)
            let y = top + CGFloat(p.gap) + 4
            switch picture.state {
            case .loading:
                // A fixed box until the size is known, so a load changes this row's height once.
                imageRect = CGRect(x: x, y: y, width: min(width, Self.imagePlaceholder.width), height: Self.imagePlaceholder.height)
                surfaces.append(TranscriptSurface(rect: imageRect, color: contentColor.withAlphaComponent(0.06), radius: 12))
            case .ready(_, let pixelWidth, let pixelHeight):
                // Its natural size on this screen, narrowed to the column and at most 360 pt tall.
                var size = CGSize(width: max(1, pixelWidth) / style.pixelRatio, height: max(1, pixelHeight) / style.pixelRatio)
                if size.width > width { size = CGSize(width: width, height: size.height * width / size.width) }
                if size.height > Self.imageMaxHeight { size = CGSize(width: size.width * Self.imageMaxHeight / size.height, height: Self.imageMaxHeight) }
                imageRect = CGRect(x: x, y: y, width: max(24, floor(size.width)), height: max(24, floor(size.height)))
                surfaces.append(TranscriptSurface(rect: imageRect, color: contentColor.withAlphaComponent(0.04), radius: 12, border: style.stroke))
                hits.append(TranscriptHit(rect: imageRect, action: .image(picture.source), label: TranscriptImageText.label(alt: picture.alt) + "。全屏查看"))
            case .failed(let message):
                let line = style.line(20)
                imageRect = CGRect(x: x, y: y, width: width, height: line + 16)
                surfaces.append(TranscriptSurface(rect: imageRect, color: contentColor.withAlphaComponent(0.05), radius: 10))
                mark("photo", x: x + 10, y: imageRect.midY - 9, size: 18, alpha: 0.45)
                add(string(message, size: 14, line: 20, color: contentColor.withAlphaComponent(0.6)),
                    x: x + 36, y: y + 8, width: width - 48, height: line, lines: 1)
                hits.append(TranscriptHit(rect: imageRect, action: .image(picture.source), label: message + "。点按重试"))
            }
            height = imageRect.maxY + 4 + bottom
        case .text, .heading, .list, .quote, .code, .table, .rule:
            let muted = p.muted
            let listDepth = p.listDepth
            let quoteDepth = p.quoteDepth
            let marker = p.marker.map { string($0, size: 16, line: 24, color: style.muted) }
            let markerWidth = marker.map { max(14, TranscriptTypography.measure($0, width: available, line: style.line(24)).width) } ?? 14
            let x = base + CGFloat(listDepth) * 22 + CGFloat(quoteDepth) * 14 + markerWidth - 14
            let width = max(1, style.width - x - 20)
            var y = top + CGFloat(p.gap)
            if kind == .heading { y += 4 }
            if kind == .code {
                let value = TranscriptTypography.runs(row.runs, style: style, size: 13, line: 19,
                                                      color: contentColor.withAlphaComponent(0.85), mono: true)
                let measured = TranscriptTypography.measure(value, width: 1_000_000, line: style.line(19))
                let codeTop: CGFloat = isFirst ? 12 : 0
                let codeBottom: CGFloat = isLast ? 12 : 0
                let h = codeTop + style.line(19) + codeBottom
                horizontalRect = CGRect(x: x, y: y, width: width, height: h)
                horizontalWidth = max(width, measured.width + 24)
                add(value, x: x + 12, y: y + codeTop, width: max(1, measured.width + 1), height: style.line(19))
                // 复制 at the block's top right (it stays put while the code scrolls sideways).
                if isFirst, let copy = row.copyText, !copy.isEmpty {
                    mark("square.on.square", x: x + width - 26, y: y + 6, size: 15, alpha: 0.45)
                    hits.append(TranscriptHit(rect: CGRect(x: x + width - 34, y: y, width: 34, height: max(30, h)),
                                              action: .copy(copy), label: "复制代码"))
                }
                height = y + h + bottom
            } else if kind == .table {
                let columns = max(1, p.columns > 0 ? p.columns : row.cells.count)
                let cellWidth = max(140, floor((width - 2 * hairline) / CGFloat(columns)))
                let values = row.cells.map {
                    TranscriptTypography.runs($0, style: style, size: 14, line: 20, color: contentColor, bold: p.header)
                }
                let sizes = values.map { TranscriptTypography.measure($0, width: cellWidth - 20, line: style.line(20)) }
                let h = max(style.line(20), sizes.map(\.height).max() ?? 0) + 12 + hairline + (isLast ? hairline : 0)
                horizontalRect = CGRect(x: x, y: y, width: width, height: h)
                horizontalWidth = CGFloat(columns) * cellWidth + 2 * hairline
                for (index, value) in values.enumerated() {
                    add(value, x: x + hairline + CGFloat(index) * cellWidth + 10, y: y + 6 + hairline,
                        width: cellWidth - 20, height: sizes[index].height)
                }
                height = y + h + bottom
            } else if kind == .rule {
                surfaces.append(TranscriptSurface(rect: CGRect(x: x, y: y + 6, width: width, height: hairline), color: style.stroke, radius: 0))
                height = y + 12 + hairline + bottom
            } else {
                let heading = kind == .heading
                let large = heading && !muted && row.level <= 2
                let size: CGFloat = muted ? (heading ? 14 : 15) : large ? 19 : heading ? 17 : 16
                let line: CGFloat = muted ? 22 : large ? 27 : 24
                let value = TranscriptTypography.runs(row.runs, style: style, size: size, line: line,
                                                      color: contentColor.withAlphaComponent(muted ? (heading ? 0.8 : 0.62) : 1), bold: heading)
                let measured = TranscriptTypography.measure(value, width: width, line: style.line(line))
                if let marker {
                    add(marker, x: x - markerWidth - 8, y: y, width: markerWidth, height: style.line(24))
                }
                add(value, x: x, y: y, width: width, height: measured.height)
                height = y + measured.height + bottom
            }
        }
        let result = NSMutableAttributedString(string: "")
        for fragment in fragments { result.append(fragment.text) }
        text = result
        height = ceil(height * style.pixelRatio) / style.pixelRatio
    }

    /// An image row before its size is known.
    static let imagePlaceholder = CGSize(width: 320, height: 200)
    static let imageMaxHeight: CGFloat = 360
}

struct TranscriptPreparedLine {
    let line: CTLine
    let origin: CGPoint
    let range: CFRange
}

struct TranscriptPreparedFragment {
    let fragment: TranscriptFragment
    let offset: Int
    let lines: [TranscriptPreparedLine]
}

/// CoreText lines for one row, prepared on the worker ahead of the viewport.
final class TranscriptTextLayout: @unchecked Sendable {
    let model: TranscriptRowModel
    let parts: [TranscriptPreparedFragment]

    init(_ model: TranscriptRowModel) {
        self.model = model
        var parts: [TranscriptPreparedFragment] = []
        var offset = 0
        for fragment in model.fragments {
            let frame = CTFramesetterCreateFrame(
                CTFramesetterCreateWithAttributedString(fragment.text), CFRange(location: 0, length: 0),
                CGPath(rect: CGRect(origin: .zero, size: fragment.rect.size), transform: nil), nil)
            let lines = CTFrameGetLines(frame) as! [CTLine]
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            let limit = fragment.maxLines > 0 ? min(lines.count, fragment.maxLines) : lines.count
            var prepared: [TranscriptPreparedLine] = []
            for index in 0..<limit {
                var line = lines[index]
                let range = CTLineGetStringRange(line)
                if fragment.maxLines > 0 && index + 1 == limit && range.location + range.length < fragment.text.length {
                    let rest = fragment.text.attributedSubstring(from: NSRange(location: range.location, length: fragment.text.length - range.location))
                    let token = NSAttributedString(string: "…", attributes: fragment.text.attributes(at: range.location, effectiveRange: nil))
                    line = CTLineCreateTruncatedLine(CTLineCreateWithAttributedString(rest), Double(fragment.rect.width), .end,
                                                     CTLineCreateWithAttributedString(token)) ?? line
                }
                prepared.append(TranscriptPreparedLine(line: line, origin: origins[index], range: range))
            }
            parts.append(TranscriptPreparedFragment(fragment: fragment, offset: offset, lines: prepared))
            offset += fragment.text.length
        }
        self.parts = parts
    }
}
