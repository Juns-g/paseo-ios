// Adapted from monocode/mobile/modules/monocode-link/ios/TranscriptRowView.swift and
// monocode/mobile/src/features/sessions/wordReveal.ts (MIT, Copyright (c) 2026 Nick).
// Mascots, reactions, the agent bubble tail and file-icon attachments are dropped; the live
// line steps the shared braille spinner (RunningCues.swift) beside its shimmer.
import CoreText
import PaseoCore
import UIKit

/// Viewport-sized canvases keep a very long code line from allocating a wide bitmap.
/// CoreText lines are prepared off-main.
private final class TranscriptTextCanvas: UIView {
    var layout: TranscriptTextLayout?
    var origin = CGPoint.zero
    var range = NSRange(location: 0, length: 0)

    override func draw(_ rect: CGRect) {
        guard let layout, range.length > 0, let context = UIGraphicsGetCurrentContext() else { return }
        for part in layout.parts {
            let fragment = part.fragment
            let localRange = NSIntersectionRange(range, NSRange(location: part.offset, length: fragment.text.length))
            guard localRange.length > 0 else { continue }
            context.saveGState()
            context.translateBy(x: fragment.rect.minX - origin.x, y: fragment.rect.maxY - origin.y)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            for prepared in part.lines {
                let line = prepared.line
                let lineRange = prepared.range
                let start = max(localRange.location - part.offset, lineRange.location)
                let finish = min(NSMaxRange(localRange) - part.offset, lineRange.location + lineRange.length)
                guard finish > start else { continue }
                context.saveGState()
                if start > lineRange.location || finish < lineRange.location + lineRange.length {
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                    let x1 = CTLineGetOffsetForStringIndex(line, start, nil)
                    let x2 = CTLineGetOffsetForStringIndex(line, finish, nil)
                    context.clip(to: CGRect(x: prepared.origin.x + min(x1, x2), y: prepared.origin.y - descent - 2,
                                            width: max(1, abs(x2 - x1)), height: ascent + descent + 4))
                }
                let runs = CTLineGetGlyphRuns(line) as! [CTRun]
                for run in runs {
                    let attributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
                    guard CTRunGetGlyphCount(run) > 0, let color = attributes[.backgroundColor] as? UIColor else { continue }
                    var position = CGPoint.zero
                    var ascent: CGFloat = 0
                    var descent: CGFloat = 0
                    CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
                    let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &ascent, &descent, nil))
                    context.setFillColor(color.cgColor)
                    let box = CGRect(x: prepared.origin.x + position.x - 2, y: prepared.origin.y - descent - 1,
                                     width: width + 4, height: ascent + descent + 2)
                    context.addPath(CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil))
                    context.fillPath()
                }
                context.textPosition = prepared.origin
                CTLineDraw(line, context)
                for run in runs {
                    guard CTRunGetGlyphCount(run) > 0 else { continue }
                    let attributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
                    guard attributes[.strikethroughStyle] != nil else { continue }
                    var position = CGPoint.zero
                    CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
                    let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
                    let font = attributes[.font] as? UIFont
                    context.setFillColor((attributes[.foregroundColor] as? UIColor ?? .label).cgColor)
                    context.fill(CGRect(x: prepared.origin.x + position.x, y: prepared.origin.y + (font?.xHeight ?? 8) / 2,
                                        width: width, height: 0.75))
                }
                context.restoreGState()
            }
            context.restoreGState()
        }
    }
}

private final class TranscriptDecorationCanvas: UIView {
    var model: TranscriptRowModel?
    var horizontalOffset: CGFloat = 0
    var horizontalWidth: CGFloat = 0
    var copied = false

    override func draw(_ rect: CGRect) {
        guard let model, let context = UIGraphicsGetCurrentContext() else { return }
        let p = model.presentation
        let rail = model.style.rail
        if model.kind == .code {
            var corners: UIRectCorner = []
            if model.isFirst { corners.formUnion([.topLeft, .topRight]) }
            if model.isLast { corners.formUnion([.bottomLeft, .bottomRight]) }
            model.contentColor.withAlphaComponent(0.05).setFill()
            UIBezierPath(roundedRect: model.horizontalRect, byRoundingCorners: corners, cornerRadii: CGSize(width: 10, height: 10)).fill()
        }
        func spine(_ x: CGFloat, branch: Bool, tail: Bool, y: CGFloat = 0, end: CGFloat? = nil) {
            rail.setFill()
            context.fill(CGRect(x: x, y: y, width: 1, height: tail ? (branch ? 9 : 0) : max(0, (end ?? bounds.height) - y)))
            if branch {
                let path = UIBezierPath()
                path.move(to: CGPoint(x: x + 0.5, y: y + 8))
                path.addQuadCurve(to: CGPoint(x: x + 8, y: y + 15.5), controlPoint: CGPoint(x: x + 0.5, y: y + 15.5))
                rail.setStroke()
                path.lineWidth = 1
                path.stroke()
            }
        }
        if model.folded { spine(28, branch: p.foldBranch, tail: p.foldTail) }
        if model.kind == .fold, case .fold(let fold) = model.action, fold.open {
            rail.setFill()
            let top = 6 + (model.style.line(22) + 16) / 2
            context.fill(CGRect(x: 28, y: top, width: 1, height: max(0, model.height - top)))
        }
        if p.quoteDepth > 0 {
            model.contentColor.withAlphaComponent(0.2).setFill()
            let top = CGFloat(p.top) + (p.quoteFirst ? CGFloat(p.gap) : 0)
            for index in 0..<p.quoteDepth {
                context.fill(CGRect(x: (model.folded ? 42 : 20) + CGFloat(p.listDepth) * 22 + CGFloat(index) * 14,
                                    y: top, width: 2, height: model.height - top - CGFloat(p.bottom)))
            }
        }
        if model.kind == .table {
            let rect = model.horizontalRect
            let hairline: CGFloat = 1 / (window?.screen.scale ?? 3)
            context.saveGState()
            context.clip(to: rect)
            let logical = CGRect(x: rect.minX - horizontalOffset + hairline / 2, y: rect.minY + hairline / 2,
                                 width: horizontalWidth - hairline, height: rect.height - hairline)
            model.style.stroke.setStroke()
            let path = UIBezierPath()
            // Only the first/last row rounds a corner; middle rows share dividers.
            let r: CGFloat = 8
            path.move(to: CGPoint(x: logical.minX, y: logical.maxY - (model.isLast ? r : 0)))
            path.addLine(to: CGPoint(x: logical.minX, y: logical.minY + (model.isFirst ? r : 0)))
            if model.isFirst {
                path.addQuadCurve(to: CGPoint(x: logical.minX + r, y: logical.minY), controlPoint: CGPoint(x: logical.minX, y: logical.minY))
                path.addLine(to: CGPoint(x: logical.maxX - r, y: logical.minY))
                path.addQuadCurve(to: CGPoint(x: logical.maxX, y: logical.minY + r), controlPoint: CGPoint(x: logical.maxX, y: logical.minY))
            } else {
                path.move(to: CGPoint(x: logical.minX, y: logical.minY))
                path.addLine(to: CGPoint(x: logical.maxX, y: logical.minY))
            }
            path.move(to: CGPoint(x: logical.maxX, y: logical.minY + (model.isFirst ? r : 0)))
            path.addLine(to: CGPoint(x: logical.maxX, y: logical.maxY - (model.isLast ? r : 0)))
            if model.isLast {
                path.addQuadCurve(to: CGPoint(x: logical.maxX - r, y: logical.maxY), controlPoint: CGPoint(x: logical.maxX, y: logical.maxY))
                path.addLine(to: CGPoint(x: logical.minX + r, y: logical.maxY))
                path.addQuadCurve(to: CGPoint(x: logical.minX, y: logical.maxY - r), controlPoint: CGPoint(x: logical.minX, y: logical.maxY))
            }
            path.lineWidth = hairline
            path.stroke()
            context.restoreGState()
        }
        for mark in model.marks {
            // The reply's copy mark (footer) or a code block's (its only mark).
            let isCopy = (model.kind == .footer && mark.rect.minX == 20) || model.kind == .code
            if copied && isCopy {
                model.contentColor.withAlphaComponent(0.08).setFill()
                UIBezierPath(roundedRect: mark.rect.insetBy(dx: -4, dy: -4), cornerRadius: 6).fill()
            }
            let image = copied && isCopy ? TranscriptSymbols.image("checkmark", size: mark.rect.width * 0.8) : mark.image
            draw(image, in: mark.rect, tint: mark.tint)
        }
        if let chevron = model.chevron {
            let image = TranscriptSymbols.image("chevron.right", size: 10, weight: .semibold)
            context.saveGState()
            context.translateBy(x: chevron.rect.midX, y: chevron.rect.midY)
            if chevron.open { context.rotate(by: .pi / 2) }
            draw(image, in: CGRect(x: -chevron.rect.width / 2, y: -chevron.rect.height / 2,
                                   width: chevron.rect.width, height: chevron.rect.height),
                 tint: model.style.faint)
            context.restoreGState()
        }
    }

    /// Draws an SF Symbol centred in `rect` at its own aspect ratio.
    private func draw(_ image: UIImage?, in rect: CGRect, tint: UIColor) {
        guard let image else { return }
        let size = image.size
        let scale = min(rect.width / max(1, size.width), rect.height / max(1, size.height))
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        image.withTintColor(tint, renderingMode: .alwaysOriginal)
            .draw(in: CGRect(x: rect.midX - fitted.width / 2, y: rect.midY - fitted.height / 2, width: fitted.width, height: fitted.height))
    }
}

/// A streamed burst still fading in. Later bursts get their own canvas, so an earlier
/// one keeps fading instead of snapping to full strength.
private struct TranscriptBurst {
    let canvas: TranscriptTextCanvas
    let start: Int
    var end: Int
    let settles: CFTimeInterval
}

/// The streaming cadence across bursts, as the RN `Cadence` in wordReveal.ts: a fade
/// three gaps long, so bursts overlap into one rolling edge.
final class TranscriptCadence {
    private var average: Double = 0.16
    private var last: CFTimeInterval?

    func burst(_ now: CFTimeInterval = CACurrentMediaTime()) {
        if let last { average = average * 0.7 + min(now - last, 1) * 0.3 }
        last = now
    }

    var fade: Double { min(0.4, max(0.12, average * 3)) }
}

final class TranscriptRowView: UIView, UIScrollViewDelegate, UIContextMenuInteractionDelegate {
    private static let streamed: Set<TranscriptRow.Kind> = [.text, .heading, .code, .table, .list, .quote]
    /// How long a word still being written is held back before it shows as is.
    private static let hold: Double = 0.15
    private let stable = TranscriptTextCanvas()
    private var bursts: [TranscriptBurst] = []
    /// End of the text on screen; a trailing half-written word waits past it.
    private var revealed = 0
    private var holdGeneration = 0
    var cadence: TranscriptCadence?
    private let decoration = TranscriptDecorationCanvas()
    private let horizontal = UIScrollView()
    private var surfaces: [UIView] = []
    private let label = UILabel()
    private let spinner = UILabel()
    private var spinnerToken: Int?
    /// Shimmer.tsx: a band of light slides through the text, masked by it.
    private let shimmer = CALayer()
    private let shimmerBand = CAGradientLayer()
    private let shimmerMask = UILabel()
    /// The label drawn once into an image; an offscreen label's own layer is not
    /// reliably drawn when used as a mask.
    private let shimmerMaskLayer = CALayer()
    private var clock: Timer?
    private var copiedUntil: Date?
    private(set) var model: TranscriptRowModel?
    private var prepared: TranscriptTextLayout?
    var onTap: ((TranscriptTap) -> Void)?
    var onSelection: ((String) -> Void)?
    /// The long-press menu for this row (nil: none, e.g. a fold or the live line).
    var onMenu: ((TranscriptRowModel) -> UIMenu?)?
    /// An image row came on screen without its picture (not read yet, or its thumbnail was evicted).
    var onImageNeeded: ((String) -> Void)?
    private let imageView = UIImageView()
    private let imageSpinner = UIActivityIndicatorView(style: .medium)
    var onHorizontalScroll: ((String, CGFloat) -> Void)?
    private var synchronizing = false
    private var presentationActive = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        stable.backgroundColor = .clear
        stable.isOpaque = false
        stable.isUserInteractionEnabled = false
        decoration.backgroundColor = .clear
        decoration.isOpaque = false
        decoration.isUserInteractionEnabled = false
        decoration.contentMode = .redraw
        addSubview(decoration)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 12
        imageView.layer.cornerCurve = .continuous
        imageView.isUserInteractionEnabled = false
        imageView.isHidden = true
        addSubview(imageView)
        imageSpinner.hidesWhenStopped = true
        addSubview(imageSpinner)
        addSubview(horizontal)
        addSubview(stable)
        addSubview(label)
        addSubview(spinner)
        horizontal.delegate = self
        horizontal.showsHorizontalScrollIndicator = false
        horizontal.alwaysBounceHorizontal = false
        horizontal.isDirectionalLockEnabled = true
        label.isUserInteractionEnabled = false
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        spinner.isUserInteractionEnabled = false
        spinner.textAlignment = .center
        layer.addSublayer(shimmer)
        shimmer.addSublayer(shimmerBand)
        shimmer.mask = shimmerMaskLayer
        shimmerBand.startPoint = CGPoint(x: 0, y: 0.5)
        shimmerBand.endPoint = CGPoint(x: 1, y: 0.5)
        shimmerBand.anchorPoint = .zero
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        // Long press: the system context menu, lifting just this row (see `menuPreview`).
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit { stopClock() }

    func configure(_ model: TranscriptRowModel, layout: TranscriptTextLayout, animate: Bool,
                   horizontalWidth: CGFloat = 0, horizontalOffset: CGFloat = 0) {
        let width = max(model.horizontalWidth, horizontalWidth)
        if self.model === model, prepared === layout {
            if abs(horizontal.contentSize.width - width) > 0.1 {
                horizontal.contentSize.width = width
                horizontal.isScrollEnabled = width > horizontal.bounds.width + 0.5
                decoration.horizontalWidth = width
                positionCanvases()
            }
            setHorizontalOffset(horizontalOffset)
            return
        }
        decoration.horizontalWidth = width
        let old = self.model
        if old?.id != model.id { copiedUntil = nil }
        self.model = model
        prepared = layout
        stopClock()
        for (index, surface) in model.surfaces.enumerated() {
            if index >= surfaces.count {
                let view = UIView()
                view.isUserInteractionEnabled = false
                view.layer.cornerCurve = .continuous
                insertSubview(view, belowSubview: decoration)
                surfaces.append(view)
            }
            let view = surfaces[index]
            view.isHidden = false
            view.frame = surface.rect
            view.backgroundColor = surface.color
            view.layer.cornerRadius = surface.radius
            view.layer.borderColor = surface.border?.cgColor
            view.layer.borderWidth = surface.border == nil ? 0 : 1 / (window?.screen.scale ?? 3)
        }
        for index in model.surfaces.count..<surfaces.count { surfaces[index].isHidden = true }
        configureImage(model)
        decoration.frame = bounds
        decoration.model = model
        decoration.copied = copiedUntil.map { $0 > Date() } ?? false
        decoration.setNeedsDisplay()
        horizontal.isHidden = model.group == nil
        if model.group != nil {
            horizontal.frame = model.horizontalRect
            horizontal.contentSize = CGSize(width: width, height: model.horizontalRect.height)
            horizontal.isScrollEnabled = horizontal.contentSize.width > horizontal.bounds.width + 0.5
            if stable.superview !== horizontal { horizontal.addSubview(stable) }
        } else if stable.superview !== self {
            insertSubview(stable, belowSubview: label)
        }
        let length = model.text.length
        let streams = animate && Self.streamed.contains(model.kind) && presentationActive && !UIAccessibility.isReduceMotionEnabled
        if old?.id != model.id || !streams {
            clearBursts()
            revealed = streams && old?.id != model.id ? 0 : length
        } else {
            // Text past the shared prefix changed; it reveals again from there.
            let before = old!.text.string as NSString
            let after = model.text.string as NSString
            var index = 0
            while index < min(before.length, after.length, revealed), before.character(at: index) == after.character(at: index) { index += 1 }
            let prefix = index < after.length ? after.rangeOfComposedCharacterSequence(at: index).location : index
            revealed = min(revealed, prefix)
            for burst in bursts where burst.start >= revealed { burst.canvas.removeFromSuperview() }
            bursts = bursts.filter { $0.start < revealed }.map {
                var burst = $0
                burst.end = min(burst.end, revealed)
                return burst
            }
        }
        stable.layout = layout
        for burst in bursts { burst.canvas.layout = layout }
        if streams {
            // A word still being written waits until it is whole, or the stream pauses.
            reveal(to: Self.wordEnd(model.text.string as NSString, from: revealed))
            if revealed < length { scheduleHold() }
        }
        updateRanges()
        positionCanvases()
        setHorizontalOffset(horizontalOffset)
        configureLive()
        configureAccessibility()
    }

    func setPresentationActive(_ active: Bool) {
        guard active != presentationActive else { return }
        presentationActive = active
        if !active, let model {
            clearBursts()
            revealed = model.text.length
            updateRanges()
        }
        configureLive()
    }

    private func configureLive() {
        stopClock()
        shimmerBand.removeAllAnimations()
        shimmer.isHidden = true
        guard let model, let live = model.liveLabel else {
            label.isHidden = true
            spinner.isHidden = true
            return
        }
        label.isHidden = false
        label.frame = live.rect
        label.font = live.font
        label.textColor = live.color
        label.text = TranscriptTypography.live(live)
        if let rect = live.spinnerRect {
            spinner.isHidden = false
            spinner.frame = rect
            spinner.font = .monospacedSystemFont(ofSize: 15 * model.style.scale, weight: .regular)
            spinner.textColor = model.style.accent
            spinner.text = SpinnerClock.frames[SpinnerClock.shared.frame]
        } else {
            spinner.isHidden = true
        }
        guard presentationActive else { return }
        if live.shimmer { startShimmer(live) }
        if live.spinnerRect != nil {
            spinnerToken = SpinnerClock.shared.observe { [weak self] frame in
                self?.spinner.text = SpinnerClock.frames[frame]
            }
        }
        if live.since != nil {
            clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let live = self.model?.liveLabel else { return }
                    self.label.text = TranscriptTypography.live(live)
                    self.drawShimmerMask(self.label.text ?? "")
                }
            }
        }
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
        if let token = spinnerToken { SpinnerClock.shared.cancel(token) }
        spinnerToken = nil
    }

    private func startShimmer(_ live: TranscriptLiveLabel) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shimmer.isHidden = false
        shimmer.frame = live.rect
        let color = model!.contentColor
        shimmerBand.colors = [color.withAlphaComponent(0).cgColor, color.cgColor, color.withAlphaComponent(0).cgColor]
        let text = label.text ?? live.text
        let width = min(live.rect.width, ceil((text as NSString).size(withAttributes: [.font: live.font]).width))
        // Each character widens the light, as the desktop's `--spread` does.
        let spread = max(1, CGFloat(live.text.count) * 2)
        shimmerBand.bounds = CGRect(x: 0, y: 0, width: spread * 2, height: live.rect.height)
        shimmerBand.position = CGPoint(x: -spread * 2, y: 0)
        shimmerMask.frame = CGRect(origin: .zero, size: live.rect.size)
        shimmerMask.font = live.font
        shimmerMask.textColor = .white
        shimmerMask.lineBreakMode = .byTruncatingTail
        drawShimmerMask(text)
        // From a quarter of the text's width before it to a quarter after.
        let animation = CABasicAnimation(keyPath: "position.x")
        animation.fromValue = -width * 0.25 - spread
        animation.toValue = width * 1.25 - spread
        animation.duration = live.duration
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        // Continue mid-sweep when a streaming row is reconfigured.
        animation.timeOffset = CACurrentMediaTime().truncatingRemainder(dividingBy: live.duration)
        shimmerBand.add(animation, forKey: "sweep")
    }

    private func drawShimmerMask(_ text: String) {
        shimmerMask.text = text
        let bounds = shimmerMask.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let image = UIGraphicsImageRenderer(bounds: bounds).image { _ in shimmerMask.drawText(in: bounds) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shimmerMaskLayer.frame = bounds
        shimmerMaskLayer.contentsScale = image.scale
        shimmerMaskLayer.contents = image.cgImage
        CATransaction.commit()
    }

    /// Where to stop showing `text` while it streams: after its last whole word. CJK text
    /// has no spaces, so any ideograph also ends a "word".
    private static func wordEnd(_ text: NSString, from: Int) -> Int {
        var end = text.length
        while end > from, !isBreak(text.character(at: end - 1)) { end -= 1 }
        return end
    }

    private static func isBreak(_ code: unichar) -> Bool {
        code == 32 || code == 10 || code == 9 || code == 13 || (code >= 0x2E80 && code <= 0x9FFF) || (code >= 0xFF00 && code <= 0xFFEF)
    }

    private func reveal(to end: Int) {
        guard end > revealed, let model else { return }
        let canvas = TranscriptTextCanvas()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isUserInteractionEnabled = false
        canvas.layout = prepared
        if model.group != nil {
            horizontal.addSubview(canvas)
        } else {
            insertSubview(canvas, belowSubview: label)
        }
        let fade = cadence?.fade ?? 0.22
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = fade
        // The desktop's fade curve.
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 0.53, 0.67, 1)
        canvas.layer.add(animation, forKey: "reveal")
        bursts.append(TranscriptBurst(canvas: canvas, start: revealed, end: end, settles: CACurrentMediaTime() + fade))
        revealed = end
        let id = model.id
        DispatchQueue.main.asyncAfter(deadline: .now() + fade + 0.02) { [weak self] in
            guard let self, self.model?.id == id else { return }
            self.settle()
        }
    }

    private func scheduleHold() {
        holdGeneration += 1
        let generation = holdGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hold) { [weak self] in
            guard let self, self.holdGeneration == generation, let model = self.model else { return }
            self.reveal(to: model.text.length)
            self.updateRanges()
            self.positionCanvases()
        }
    }

    /// Bursts that finished fading go back into the one stable canvas.
    private func settle() {
        let now = CACurrentMediaTime()
        guard bursts.first.map({ $0.settles <= now + 0.01 }) == true else { return }
        while let first = bursts.first, first.settles <= now + 0.01 {
            first.canvas.removeFromSuperview()
            bursts.removeFirst()
        }
        updateRanges()
    }

    private func clearBursts() {
        holdGeneration += 1
        for burst in bursts { burst.canvas.removeFromSuperview() }
        bursts.removeAll()
    }

    private func updateRanges() {
        stable.range = NSRange(location: 0, length: bursts.first?.start ?? revealed)
        stable.setNeedsDisplay()
        for burst in bursts {
            burst.canvas.range = NSRange(location: burst.start, length: burst.end - burst.start)
            burst.canvas.setNeedsDisplay()
        }
    }

    func setHorizontalOffset(_ offset: CGFloat) {
        guard let model, model.group != nil else { return }
        let x = min(max(0, offset), max(0, horizontal.contentSize.width - horizontal.bounds.width))
        if abs(horizontal.contentOffset.x - x) < 0.1 && stable.frame.size == horizontal.bounds.size
            && stable.origin == CGPoint(x: model.horizontalRect.minX + x, y: model.horizontalRect.minY) {
            return
        }
        synchronizing = true
        if abs(horizontal.contentOffset.x - x) > 0.1 { horizontal.contentOffset.x = x }
        positionCanvases()
        synchronizing = false
    }

    private func positionCanvases() {
        guard let model else { return }
        for canvas in [stable] + bursts.map(\.canvas) {
            if model.group != nil {
                canvas.frame = CGRect(x: horizontal.contentOffset.x, y: 0, width: horizontal.bounds.width, height: horizontal.bounds.height)
                canvas.origin = CGPoint(x: model.horizontalRect.minX + horizontal.contentOffset.x, y: model.horizontalRect.minY)
            } else {
                let top = min(0, model.fragments.map { $0.rect.minY }.min() ?? 0)
                canvas.frame = CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
                canvas.origin = CGPoint(x: 0, y: top)
            }
            canvas.setNeedsDisplay()
        }
        decoration.horizontalOffset = model.group == nil ? 0 : horizontal.contentOffset.x
        decoration.setNeedsDisplay()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        positionCanvases()
        if !synchronizing, let group = model?.group { onHorizontalScroll?(group, horizontal.contentOffset.x) }
    }

    /// The picture of an image row: a spinner over the placeholder, the cached thumbnail, or nothing (a
    /// failed row draws its own line).
    private func configureImage(_ model: TranscriptRowModel) {
        guard let picture = model.image else {
            imageView.isHidden = true
            imageView.image = nil
            imageSpinner.stopAnimating()
            return
        }
        imageView.frame = model.imageRect
        switch picture.state {
        case .loading:
            imageView.isHidden = true
            imageView.image = nil
            imageSpinner.center = CGPoint(x: model.imageRect.midX, y: model.imageRect.midY)
            imageSpinner.startAnimating()
            onImageNeeded?(picture.source)
        case .ready(let key, _, _):
            imageSpinner.stopAnimating()
            imageView.isHidden = false
            if let thumbnail = TranscriptImageCache.shared.thumbnail(key) {
                imageView.image = thumbnail
            } else {
                imageView.image = nil
                let id = model.id
                TranscriptImageCache.shared.whenStored(key) { [weak self] thumbnail in
                    guard let self, self.model?.id == id else { return }
                    self.imageView.image = thumbnail
                }
                onImageNeeded?(picture.source)
            }
        case .failed:
            imageView.isHidden = true
            imageView.image = nil
            imageSpinner.stopAnimating()
        }
    }

    func reuse() {
        stopClock()
        imageView.image = nil
        imageView.isHidden = true
        imageSpinner.stopAnimating()
        onImageNeeded = nil
        horizontal.setContentOffset(horizontal.contentOffset, animated: false)
        model = nil
        prepared = nil
        layer.removeAllAnimations()
        stable.layout = nil
        clearBursts()
        decoration.model = nil
        shimmerBand.removeAllAnimations()
        onTap = nil
        onSelection = nil
        onMenu = nil
        onHorizontalScroll = nil
        accessibilityElements = nil
        removeFromSuperview()
    }

    // MARK: Context menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let model, let menu = onMenu?(model) else { return nil }
        return UIContextMenuConfiguration(identifier: model.id as NSString, previewProvider: nil) { _ in menu }
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        menuPreview()
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        menuPreview()
    }

    /// Lifts only the pressed message: its bubble, card or picture when it has one, else the row's own
    /// text, in a rounded shape. A row taller than ~45% of the window is cut to its top part.
    private func menuPreview() -> UITargetedPreview? {
        guard let model, window != nil else { return nil }
        var rect: CGRect
        var radius: CGFloat = 12
        if model.kind == .image, !model.imageRect.isEmpty {
            rect = model.imageRect
        } else if let surface = model.surfaces.max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }),
                  surface.rect.width > bounds.width * 0.3 {
            rect = surface.rect
            radius = max(surface.radius, 8)
        } else if !model.cardRect.isEmpty {
            rect = model.cardRect
        } else {
            rect = bounds.insetBy(dx: -6, dy: 0)
        }
        if model.group != nil { rect.origin.x = max(0, rect.origin.x - horizontal.contentOffset.x) }
        let limit = max(120, (window?.bounds.height ?? 800) * 0.45)
        if rect.height > limit { rect.size.height = limit }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        parameters.backgroundColor = .systemBackground
        return UITargetedPreview(view: self, parameters: parameters)
    }

    /// VoiceOver: the same items as the long-press menu, flattened (a submenu's items carry its title).
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard let model, let menu = onMenu?(model) else { return nil }
            return Self.flatten(menu.children, prefix: nil)
        }
        set {}
    }

    private static func flatten(_ elements: [UIMenuElement], prefix: String?) -> [UIAccessibilityCustomAction] {
        elements.flatMap { element -> [UIAccessibilityCustomAction] in
            if let menu = element as? UIMenu {
                let title = menu.title.isEmpty ? prefix : [prefix, menu.title].compactMap { $0 }.joined(separator: "：")
                return flatten(menu.children, prefix: title)
            }
            guard let action = element as? UIAction else { return [] }
            let name = [prefix, action.title].compactMap { $0 }.joined(separator: "：")
            return [UIAccessibilityCustomAction(name: name) { _ in
                action.performWithSender(nil, target: nil)
                return true
            }]
        }
    }

    private func perform(_ action: TranscriptTap) {
        switch action {
        case .toggle: UISelectionFeedbackGenerator().selectionChanged()
        case .copy:
            copiedUntil = Date().addingTimeInterval(2)
            decoration.copied = true
            decoration.setNeedsDisplay()
            let id = model?.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.model?.id == id, self.copiedUntil.map({ $0 <= Date() }) == true else { return }
                self.decoration.copied = false
                self.decoration.setNeedsDisplay()
            }
        default: break
        }
        onTap?(action)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard let model, let layout = prepared else { return }
        let point = gesture.location(in: self)
        for hit in model.hits where hit.rect.contains(point) {
            perform(hit.action)
            return
        }
        var translated = point
        if model.group != nil { translated.x += horizontal.contentOffset.x }
        for part in layout.parts where part.fragment.rect.contains(translated) {
            let local = CGPoint(x: translated.x - part.fragment.rect.minX, y: part.fragment.rect.maxY - translated.y)
            for line in part.lines {
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let width = CGFloat(CTLineGetTypographicBounds(line.line, &ascent, &descent, nil))
                guard local.y >= line.origin.y - descent - 3 && local.y <= line.origin.y + ascent + 3,
                      local.x >= line.origin.x, local.x <= line.origin.x + width else { continue }
                let index = CTLineGetStringIndexForPosition(line.line, CGPoint(x: local.x - line.origin.x, y: 0))
                if index >= 0 && index < part.fragment.text.length,
                   let link = part.fragment.text.attribute(.link, at: index, effectiveRange: nil) as? String,
                   let url = URL(string: link) {
                    perform(.link(url))
                    return
                }
            }
        }
        // Nothing to act on: a tap on the transcript lets go of the keyboard.
        window?.endEditing(true)
    }

    private func configureAccessibility() {
        guard let model else { return }
        isAccessibilityElement = model.hits.count <= 1
        accessibilityLabel = model.liveLabel.map { TranscriptTypography.live($0) }
            ?? model.image.map { picture in
                if case .failed(let message) = picture.state { message } else { TranscriptImageText.label(alt: picture.alt) }
            }
            ?? model.text.string
        accessibilityTraits = model.hits.isEmpty ? .staticText : .button
        accessibilityHint = model.hits.first?.label ?? "长按显示菜单"
        if model.hits.count > 1 {
            accessibilityElements = model.hits.map { hit in
                let element = TranscriptAccessibilityAction(accessibilityContainer: self)
                element.accessibilityLabel = hit.label
                element.accessibilityTraits = .button
                element.accessibilityFrameInContainerSpace = hit.rect
                element.activate = { [weak self] in self?.perform(hit.action) }
                return element
            }
        } else {
            accessibilityElements = nil
        }
    }

    override func accessibilityActivate() -> Bool {
        if let hit = model?.hits.first {
            perform(hit.action)
        } else if let model {
            onSelection?(model.source ?? model.id)
        }
        return true
    }
}

private final class TranscriptAccessibilityAction: UIAccessibilityElement {
    var activate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        activate?()
        return true
    }
}
