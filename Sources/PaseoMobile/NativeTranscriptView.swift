// Adapted from monocode/mobile/modules/monocode-link/ios/NativeTranscriptView.swift
// (MIT, Copyright (c) 2026 Nick). ExpoView, its event dispatchers and the JSON props are
// replaced by Swift closures and a TranscriptInput; keyboard avoidance comes from SwiftUI's
// safe area (the view is resized and its insets updated), so the keyboard observer is dropped.
import PaseoCore
import UIKit

private final class TranscriptDisplayTarget: NSObject {
    weak var view: NativeTranscriptView?
    @MainActor @objc func tick(_ link: CADisplayLink) { view?.advanceFollow(link) }
}

final class NativeTranscriptView: UIView, UIScrollViewDelegate {
    /// Gap between the header's bottom edge and the anchored prompt's row (which adds its own
    /// 10 pt above the bubble). Transcript.tsx lifts its day stamp under the header instead.
    private static let anchorLift: CGFloat = 6
    var onTap: ((TranscriptTap) -> Void)?
    var onSelection: ((String) -> Void)?
    /// A row's long-press menu (`TranscriptMenus`).
    var onMenu: ((TranscriptRowModel) -> UIMenu?)?
    var onLoadOlder: (() -> Void)?
    /// An image row on screen needs its picture; called after layout, never during it.
    var onImageNeeded: ((String) -> Void)?
    /// When this phone last sent a message here; only such a prompt anchors under the header.
    var sentAt: Date?
    /// Called once the first rows are on screen (bench and logs).
    var onFirstContent: (() -> Void)?
    var hasOlder = false
    private let scroll = UIScrollView()
    private let session = TranscriptSession()
    private var style = TranscriptStyle()
    private var frameData: TranscriptLayoutFrame?
    private var visible: [String: TranscriptRowView] = [:]
    private var pool: [TranscriptRowView] = []
    private var horizontalOffsets: [String: CGFloat] = [:]
    /// The readable column rows are laid out in (the whole width on a phone); the scroll view,
    /// its indicator and the background stay full width.
    private var column = (x: CGFloat(0), width: CGFloat(0))
    /// Horizontal safe-area insets from SwiftUI: the iPad sidebar floats over the leading edge, and the
    /// column centres beside it, on the composer's centre line.
    private var leading: CGFloat = 0
    private var trailing: CGFloat = 0
    private var top: CGFloat = 0
    private var bottom: CGFloat = 0
    private var active = true
    private var foreground = true
    private var initialized = false
    /// Blank space under the latest message so it can rest under the header.
    private var anchoring = false
    /// Whether following scrolls to that message rather than to the end.
    private var pinned = false
    private var following = true
    private let cadence = TranscriptCadence()
    /// A fold or "展开全文" tapped and the state it had, until the frame showing it flipped arrives.
    private var toggle: (id: String, open: Bool)?
    /// Clips the rows a fold reveals or hides, as Collapsible.tsx does.
    private var fold: UIView?
    private var foldAnimator: UIViewPropertyAnimator?
    private var foldLeaving: [TranscriptRowView] = []
    private var loadingOlder = false
    private var observations: [NSObjectProtocol] = []
    private var displayLink: CADisplayLink?
    private let displayTarget = TranscriptDisplayTarget()
    private var lastTick: CFTimeInterval = 0
    // Newest complete worker frame wins if the main thread is occupied.
    private let relayLock = NSLock()
    private nonisolated(unsafe) var relayFrame: TranscriptLayoutFrame?
    private nonisolated(unsafe) var relayScheduled = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        scroll.showsVerticalScrollIndicator = true
        // Rows handle their own taps; one between or below them lets go of the keyboard.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside(_:)))
        tap.cancelsTouchesInView = false
        scroll.addGestureRecognizer(tap)
        addSubview(scroll)
        displayTarget.view = self
        session.onFrame = { [weak self] frame in self?.enqueue(frame) }
        let center = NotificationCenter.default
        observations.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setForeground(false) }
        })
        observations.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setForeground(true) }
        })
        observations.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.session.purge()
                self?.pool.removeAll()
            }
        })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    isolated deinit {
        session.stop()
        displayLink?.invalidate()
        for observer in observations { NotificationCenter.default.removeObserver(observer) }
    }

    @objc private func tappedOutside(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: scroll)
        var hit = scroll.hitTest(point, with: nil)
        while let view = hit, view !== scroll {
            if view is TranscriptRowView { return }
            hit = view.superview
        }
        window?.endEditing(true)
    }

    // MARK: Inputs

    private var lastInput: TranscriptInput?

    func update(_ input: TranscriptInput) {
        lastInput = input
        session.update(input)
        // A prompt without a reply reads as stopped only once it has settled (see TranscriptInput.now);
        // project again then, in case nothing else updates the view.
        if let now = input.now, !input.isRunning, case .row(let row)? = input.items.last, row.kind == .user,
           now - row.time <= TranscriptProjector.stopSettleMs {
            let wait = (TranscriptProjector.stopSettleMs - (now - row.time)) / 1000 + 1.2
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, var input = self.lastInput, input.now == now else { return }
                input.now = Date().timeIntervalSince1970.rounded(.down) * 1000
                self.update(input)
            }
        }
    }

    func setAppearance(fontSize: CGFloat, dark: Bool, accent: UIColor) {
        let next = TranscriptStyle(width: column.width, fontSize: fontSize, dark: dark, accent: accent,
                                   pixelRatio: window?.screen.scale ?? traitCollection.displayScale)
        guard next != style else { return }
        style = next
        publishViewport()
    }

    func setInsets(top: CGFloat, bottom: CGFloat, leading: CGFloat = 0, trailing: CGFloat = 0) {
        if leading != self.leading || trailing != self.trailing {
            // Sidebar shown or hidden, rotation, a window resize: lay the column out again.
            self.leading = leading
            self.trailing = trailing
            setNeedsLayout()
        }
        guard top != self.top || bottom != self.bottom else { return }
        let atEnd = scroll.contentSize.height - scroll.bounds.height - scroll.contentOffset.y < 70
        let grew = bottom > self.bottom
        self.top = top
        self.bottom = bottom
        updateGeometry()
        // The keyboard and a growing composer lift the end only when already there.
        if initialized, following || (atEnd && grew) {
            stopFollowingAnimation()
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                self.scroll.contentOffset.y = self.targetOffset()
            }
        }
    }

    func setActive(_ value: Bool) {
        active = value
        for row in visible.values { row.setPresentationActive(value && foreground) }
        if !value { stopFollowingAnimation() }
    }

    func setLoadingOlder(_ value: Bool) {
        if !value { loadingOlder = false }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The first appearance can be set before there is a screen to take the scale from.
        if let scale = window?.screen.scale, scale >= 1, style.pixelRatio != scale {
            style.pixelRatio = scale
            publishViewport()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        // The larger of what SwiftUI measured and UIKit's own insets, so either one reporting the
        // sidebar keeps the column out from under it.
        column = ReadableColumn.frame(in: bounds.width, leading: max(leading, safeAreaInsets.left),
                                      trailing: max(trailing, safeAreaInsets.right),
                                      scale: window?.screen.scale ?? traitCollection.displayScale)
        #if DEBUG
        showColumnGuides()
        #endif
        if style.width != column.width {
            style.width = column.width
        }
        publishViewport()
        updateGeometry()
        displayRows()
    }


    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    #if DEBUG
    /// `-PaseoColumnGuides YES`: hairlines at the column's edges, to check it against the composer.
    private var guides: [UIView] = []

    private func showColumnGuides() {
        guard UserDefaults.standard.bool(forKey: "PaseoColumnGuides") else { return }
        if guides.isEmpty {
            guides = (0..<2).map { _ in
                let line = UIView()
                line.backgroundColor = .systemPink
                line.isUserInteractionEnabled = false
                addSubview(line)
                return line
            }
        }
        guides[0].frame = CGRect(x: column.x, y: 0, width: 1, height: bounds.height)
        guides[1].frame = CGRect(x: column.x + column.width - 1, y: 0, width: 1, height: bounds.height)
        for line in guides { bringSubviewToFront(line) }
    }
    #endif

    private func setForeground(_ value: Bool) {
        foreground = value
        for row in visible.values { row.setPresentationActive(value && active) }
        if !value { stopFollowingAnimation() }
    }

    private nonisolated func enqueue(_ frame: TranscriptLayoutFrame) {
        relayLock.lock()
        relayFrame = frame
        if relayScheduled {
            relayLock.unlock()
            return
        }
        relayScheduled = true
        relayLock.unlock()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.relayLock.lock()
                let newest = self.relayFrame
                self.relayFrame = nil
                self.relayScheduled = false
                self.relayLock.unlock()
                if let newest { self.apply(newest) }
            }
        }
    }

    private func apply(_ frame: TranscriptLayoutFrame) {
        let old = frameData
        let wasInitialized = initialized
        if frame.rows.isEmpty {
            frameData = frame
            updateGeometry()
            displayRows()
            return
        }
        let changed = old?.version != frame.version
        let oldIndex = old?.index(at: max(0, scroll.contentOffset.y - top)) ?? 0
        let anchorID = old.flatMap { $0.rows.isEmpty ? nil : $0.rows[oldIndex].id }
        let delta = old.map { scroll.contentOffset.y - top - $0.offsets[min(oldIndex, $0.rows.count)] } ?? 0
        // Only a send from this phone anchors (reserving room under it for the reply). Opening a
        // conversation, or its live rows replacing an older cache, never does: a finished turn would
        // sit over blank space. The phone's own clock times it, so a Mac's clock skew can't matter.
        let justSent = sentAt.map { Date().timeIntervalSince($0) < 60 } ?? false
        let newPrompt = wasInitialized && justSent && frame.lastUserID != old?.lastUserID && frame.lastUserID != nil
        frameData = frame
        if changed { horizontalOffsets = horizontalOffsets.filter { frame.groupWidths[$0.key] != nil } }
        if loadingOlder, frame.rows.first?.id != old?.rows.first?.id || !hasOlder { loadingOlder = false }
        // Every message sent anchors under the header, as Transcript.tsx.
        if newPrompt {
            following = true
            anchoring = true
            pinned = true
        } else if wasInitialized, anchoring, !frame.isRunning {
            // The reserve is for a live turn only. Once the agent is idle and something follows the
            // prompt (reply, "已停止", error) — or the send is no longer fresh — drop the blank space
            // and settle at the end. Not on the cancelled turn's own idle right after an interrupting
            // send (nothing follows the new prompt yet), and not dependent on seeing a running frame,
            // which coalescing can drop on a fast turn.
            let prompt = frame.rows.lastIndex { $0.id == frame.lastUserID }
            let answered = prompt.map { $0 + 1 < frame.rows.count } ?? true
            if answered || !justSent {
                anchoring = false
                pinned = false
                following = true
            }
        }
        var folding = false
        if let toggle, let row = frame.rows.last(where: { $0.id == toggle.id }), let open = row.action.isOpen, open != toggle.open {
            folding = old != nil
            self.toggle = nil
        }
        if wasInitialized && changed && !folding { cadence.burst() }
        updateGeometry()
        if !initialized {
            initialized = true
            // A running turn opens with its prompt under the header; otherwise at the end.
            anchoring = frame.isRunning
            pinned = anchoring
            updateGeometry()
            scroll.contentOffset.y = targetOffset()
            scroll.alpha = 0
            UIView.animate(withDuration: 0.25) { self.scroll.alpha = 1 }
        } else if newPrompt {
            stopFollowingAnimation()
            startFollowingAnimation()
        } else if changed && !following, let anchorID, let index = frame.rows.firstIndex(where: { $0.id == anchorID }) {
            // Bounds preserves UIKit's deceleration while content above moves.
            var bounds = scroll.bounds
            bounds.origin.y = top + frame.offsets[index] + delta
            scroll.bounds = bounds
        } else if following {
            startFollowingAnimation()
        }
        if folding, let old {
            foldRows(from: old)
        } else {
            displayRows(animate: wasInitialized && changed && !loadingOlder)
        }
        publishViewport()
        if !wasInitialized, !visible.isEmpty {
            onFirstContent?()
            onFirstContent = nil
        }
        #if DEBUG
        applyDebugScroll()
        #endif
    }

    /// Rows under a fold slide while what it holds is clipped open or shut, and rows already
    /// on screen keep their text as is. Core Animation runs it all.
    private func foldRows(from old: TranscriptLayoutFrame) {
        finishFold()
        guard let frame = frameData else { return }
        var before: [String: CGFloat] = [:]
        before.reserveCapacity(old.rows.count)
        for (index, row) in old.rows.enumerated() { before[row.id] = top + old.offsets[index] }
        var after: [String: Int] = [:]
        after.reserveCapacity(frame.rows.count)
        for (index, row) in frame.rows.enumerated() { after[row.id] = index }
        let shown = visible.mapValues(\.frame)
        let leaving = displayRows(holding: true)
        // The first run of rows that came or went is what the fold opened or shut.
        var block: (y: CGFloat, height: CGFloat, ids: Set<String>, opening: Bool)?
        if let start = frame.rows.firstIndex(where: { before[$0.id] == nil }) {
            var end = start
            while end + 1 < frame.rows.count, before[frame.rows[end + 1].id] == nil { end += 1 }
            block = (top + frame.offsets[start], frame.offsets[end + 1] - frame.offsets[start], Set(frame.rows[start...end].map(\.id)), true)
        } else if let start = old.rows.firstIndex(where: { after[$0.id] == nil }) {
            var end = start
            while end + 1 < old.rows.count, after[old.rows[end + 1].id] == nil { end += 1 }
            block = (top + old.offsets[start], old.offsets[end + 1] - old.offsets[start], Set(old.rows[start...end].map(\.id)), false)
        }
        var moves: [(TranscriptRowView, CGRect)] = []
        if let block {
            let clip = UIView(frame: CGRect(x: 0, y: block.y, width: bounds.width, height: block.opening ? 0 : block.height))
            clip.clipsToBounds = true
            clip.isUserInteractionEnabled = block.opening
            scroll.addSubview(clip)
            fold = clip
            let inside = block.opening ? Array(visible.values) : Array(leaving.values)
            for row in inside where block.ids.contains(row.model?.id ?? "") {
                row.frame.origin.y -= block.y
                clip.addSubview(row)
            }
        }
        for (id, row) in visible where row.superview === scroll {
            let target = row.frame
            guard let y = shown[id]?.minY ?? before[id], abs(y - target.minY) > 0.1 else { continue }
            row.frame.origin.y = y
            moves.append((row, target))
        }
        for (id, row) in leaving {
            foldLeaving.append(row)
            if row.superview === scroll, let index = after[id] {
                moves.append((row, CGRect(origin: CGPoint(x: row.frame.minX, y: top + frame.offsets[index]), size: row.frame.size)))
            }
        }
        let animator = UIViewPropertyAnimator(duration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.28,
                                              controlPoint1: CGPoint(x: 0.4, y: 0), controlPoint2: CGPoint(x: 0.2, y: 1)) { [fold] in
            for (row, target) in moves { row.frame = target }
            if let fold, let block { fold.frame.size.height = block.opening ? block.height : 0 }
        }
        animator.isUserInteractionEnabled = true
        animator.addCompletion { [weak self] _ in self?.finishFold() }
        foldAnimator = animator
        animator.startAnimation()
    }

    private func finishFold() {
        let animator = foldAnimator
        foldAnimator = nil
        if animator?.state == .active {
            animator?.stopAnimation(false)
            animator?.finishAnimation(at: .end)
        }
        for row in foldLeaving {
            row.reuse()
            if pool.count < 40 { pool.append(row) }
        }
        foldLeaving.removeAll()
        guard let clip = fold else { return }
        fold = nil
        for case let row as TranscriptRowView in clip.subviews where row.model != nil {
            row.frame.origin.y += clip.frame.minY
            scroll.addSubview(row)
        }
        clip.removeFromSuperview()
        displayRows()
    }

    private func updateGeometry() {
        guard let frame = frameData else { return }
        var height = top + frame.height + bottom
        if let anchor = anchorOffset(frame) {
            // Keyboard and composer growth absorb into this space rather than moving rows.
            height = max(height, anchor + scroll.bounds.height)
        }
        scroll.contentSize = CGSize(width: bounds.width, height: max(scroll.bounds.height, height))
        scroll.verticalScrollIndicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
        if initialized && following && !scroll.isDragging && !scroll.isDecelerating { startFollowingAnimation() }
    }

    /// The offset that rests the latest message under the header.
    private func anchorOffset(_ frame: TranscriptLayoutFrame) -> CGFloat? {
        guard anchoring, let id = frame.lastUserID, let index = frame.rows.lastIndex(where: { $0.id == id }) else { return nil }
        return max(0, frame.offsets[index] - Self.anchorLift)
    }

    private func targetOffset() -> CGFloat {
        let end = max(0, scroll.contentSize.height - scroll.bounds.height)
        if pinned, let frame = frameData, let anchor = anchorOffset(frame) { return min(anchor, end) }
        return end
    }

    func jumpToEnd() {
        pinned = false
        following = true
        updateGeometry()
        startFollowingAnimation()
    }

    private func startFollowingAnimation() {
        guard active && foreground && initialized && following && !scroll.isDragging && !scroll.isDecelerating,
              abs(targetOffset() - scroll.contentOffset.y) > 0.5, displayLink == nil else { return }
        let link = CADisplayLink(target: displayTarget, selector: #selector(TranscriptDisplayTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTick = 0
    }

    fileprivate func advanceFollow(_ link: CADisplayLink) {
        guard following && !scroll.isDragging && !scroll.isDecelerating else {
            stopFollowingAnimation()
            return
        }
        let target = targetOffset()
        let dt = min(0.05, lastTick == 0 ? link.duration : link.timestamp - lastTick)
        lastTick = link.timestamp
        let distance = target - scroll.contentOffset.y
        if abs(distance) < 0.5 {
            scroll.contentOffset.y = target
            stopFollowingAnimation()
            return
        }
        scroll.contentOffset.y += distance * (1 - exp(-20 * dt))
    }

    private func stopFollowingAnimation() {
        displayLink?.invalidate()
        displayLink = nil
        lastTick = 0
    }

    /// Returns, rather than reuses, rows that left the screen when `holding`.
    @discardableResult
    private func displayRows(animate: Bool = false, holding: Bool = false) -> [String: TranscriptRowView] {
        guard let frame = frameData, !frame.rows.isEmpty else {
            for row in visible.values { row.reuse() }
            visible.removeAll()
            return [:]
        }
        let from = frame.index(at: max(0, scroll.contentOffset.y - top - 120))
        let to = frame.index(at: scroll.contentOffset.y + bounds.height - top + 120)
        var keep = Set<String>()
        for index in from...max(from, to) {
            let model = frame.rows[index]
            keep.insert(model.id)
            guard let prepared = frame.prepared[model.id] else { continue }
            let row = visible[model.id] ?? pool.popLast() ?? TranscriptRowView(frame: .zero)
            if visible[model.id] == nil {
                scroll.addSubview(row)
                visible[model.id] = row
            }
            let y = top + frame.offsets[index]
            row.onImageNeeded = { [weak self] source in
                DispatchQueue.main.async { self?.onImageNeeded?(source) }
            }
            row.frame = CGRect(x: column.x, y: row.superview === fold ? y - (fold?.frame.minY ?? 0) : y, width: column.width, height: model.height)
            row.configure(model, layout: prepared, animate: animate,
                          horizontalWidth: model.group.flatMap { frame.groupWidths[$0] } ?? 0,
                          horizontalOffset: model.group.flatMap { horizontalOffsets[$0] } ?? 0)
            row.cadence = cadence
            row.setPresentationActive(active && foreground)
            row.onHorizontalScroll = { [weak self, weak row] group, offset in
                guard let self, let row else { return }
                self.horizontalOffsets[group] = offset
                for peer in self.visible.values where peer !== row && peer.model?.group == group { peer.setHorizontalOffset(offset) }
            }
            row.onTap = { [weak self, weak row] action in
                if case .toggle(let id) = action, let open = row?.model?.action.isOpen { self?.toggle = (id, open) }
                self?.onTap?(action)
            }
            row.onSelection = { [weak self] id in self?.onSelection?(id) }
            row.onMenu = { [weak self] model in self?.onMenu?(model) }
        }
        var held: [String: TranscriptRowView] = [:]
        for id in Array(visible.keys) where !keep.contains(id) {
            guard let row = visible.removeValue(forKey: id) else { continue }
            if holding {
                held[id] = row
            } else {
                row.reuse()
                if pool.count < 40 { pool.append(row) }
            }
        }
        return held
    }

    private func publishViewport() {
        session.configure(style: style, viewport: initialized
            ? CGRect(x: 0, y: max(0, scroll.contentOffset.y - top), width: bounds.width, height: bounds.height)
            : .zero)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // The blank space stays until the next message, so nothing jumps under the finger.
        following = false
        pinned = false
        stopFollowingAnimation()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        displayRows()
        publishViewport()
        // While the user moves it (drag or fling), it follows the reply only near the end: a drag that
        // starts at the end and goes up stops following, so a streamed frame or a loaded image no
        // longer pulls it back down. (This used to only ever switch following on.)
        if initialized && (scroll.isDragging || scroll.isDecelerating) {
            following = TranscriptFollow.follows(contentHeight: scroll.contentSize.height, viewportHeight: bounds.height,
                                                 offset: scroll.contentOffset.y)
        }
        if initialized && scroll.contentOffset.y < top + 600, hasOlder, !loadingOlder {
            loadingOlder = true
            onLoadOlder?()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if following { startFollowingAnimation() }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if following && !decelerate { startFollowingAnimation() }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        following = false
        pinned = false
        return true
    }

    /// 选择文本: the message in a sheet whose text can be selected (a form sheet on iPad).
    func presentSelection(_ content: TranscriptSelection) {
        guard !content.text.isEmpty, active else { return }
        let controller = TranscriptSelectionController(content: content, fontSize: 16 * style.scale)
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .formSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        present(navigation)
    }

    /// The share sheet, anchored on the row on iPad.
    func presentShare(_ items: [Any], from row: TranscriptRowModel?) {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        anchor(controller.popoverPresentationController, on: row)
        present(controller)
    }

    /// An action sheet (回退 confirmation): one destructive choice and 取消.
    func confirm(title: String, message: String, action: String, from row: TranscriptRowModel?, perform: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: action, style: .destructive) { _ in perform() })
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        anchor(alert.popoverPresentationController, on: row)
        present(alert)
    }

    func presentFailure(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert)
    }

    /// The copy confirmation: a success tap and a short note under the header.
    func confirmCopied(_ text: String) {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        toast?.removeFromSuperview()
        let label = PaddedLabel()
        label.text = text
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .label
        label.backgroundColor = .secondarySystemBackground
        label.layer.cornerRadius = 16
        label.layer.cornerCurve = .continuous
        label.clipsToBounds = true
        label.sizeToFit()
        label.center = CGPoint(x: bounds.midX, y: top + 12 + label.bounds.height / 2)
        label.alpha = 0
        label.accessibilityTraits = .staticText
        addSubview(label)
        toast = label
        UIAccessibility.post(notification: .announcement, argument: text)
        UIView.animate(withDuration: 0.18) { label.alpha = 1 }
        UIView.animate(withDuration: 0.25, delay: 1.3, options: []) { label.alpha = 0 } completion: { _ in
            label.removeFromSuperview()
        }
    }

    private var toast: UIView?

    /// Presents from the controller hosting the transcript. A menu action runs while the context menu is
    /// still going away, so a controller that is busy presenting is tried again for a moment.
    private func present(_ controller: UIViewController, attempt: Int = 0) {
        var responder: UIResponder? = self
        while let current = responder, !(current is UIViewController) { responder = current.next }
        guard let parent = responder as? UIViewController, window != nil else { return }
        if parent.presentedViewController == nil, !parent.isBeingPresented, !parent.isBeingDismissed {
            parent.present(controller, animated: true)
        } else if attempt < 10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.present(controller, attempt: attempt + 1) }
        }
    }

    private func anchor(_ popover: UIPopoverPresentationController?, on row: TranscriptRowModel?) {
        guard let popover else { return }
        if let row, let view = visible[row.id] {
            popover.sourceView = view
            popover.sourceRect = view.bounds
        } else {
            popover.sourceView = self
            popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        }
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let delta: CGFloat = direction == .up ? -1 : direction == .down ? 1 : 0
        guard delta != 0 else { return false }
        following = false
        pinned = false
        scroll.setContentOffset(CGPoint(x: 0, y: min(max(0, scroll.contentOffset.y + delta * bounds.height * 0.8),
                                                     max(0, scroll.contentSize.height - bounds.height))), animated: false)
        UIAccessibility.post(notification: .pageScrolled, argument: nil)
        return true
    }

    #if DEBUG
    /// `-PaseoScroll <fraction>`: set once the conversation's live rows are in; jumps there, then stays
    /// (it doesn't follow the reply, and rows loading above keep it on the same messages).
    var debugScroll: CGFloat? {
        didSet { applyDebugScroll() }
    }
    private var debugScrolled = false

    private func applyDebugScroll() {
        guard let fraction = debugScroll, !debugScrolled, initialized, frameData?.rows.isEmpty == false else { return }
        debugScrolled = true
        // After the frame that brought the live rows has been laid out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.benchScroll(to: fraction) }
    }

    /// Bench: jump to a fraction of the content height (0 = top, 1 = end), as a fast fling would.
    func benchScroll(to fraction: CGFloat) {
        following = fraction >= 1
        pinned = false
        let end = max(0, scroll.contentSize.height - scroll.bounds.height)
        scroll.contentOffset.y = end * min(1, max(0, fraction))
    }

    var benchRowCount: Int { frameData?.rows.count ?? 0 }
    #endif
}
