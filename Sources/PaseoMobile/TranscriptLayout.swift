// Adapted from monocode/mobile/modules/monocode-link/ios/TranscriptLayout.swift and
// TranscriptSession.swift (MIT, Copyright (c) 2026 Nick). The Rust watch/projection worker
// becomes a serial queue running PaseoCore's TranscriptProjector over the folded timeline.
import CoreText
import Foundation
import PaseoCore
import UIKit

struct TranscriptLayoutFrame: @unchecked Sendable {
    let version: Int
    let rows: [TranscriptRowModel]
    let offsets: [CGFloat]
    let prepared: [String: TranscriptTextLayout]
    let groupWidths: [String: CGFloat]
    let lastUserID: String?
    let isRunning: Bool
    var height: CGFloat { offsets.last ?? 0 }

    func index(at y: CGFloat) -> Int {
        var lo = 0
        var hi = rows.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if offsets[mid + 1] <= y { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, max(0, rows.count - 1))
    }
}

/// Confined to the transcript worker. UIKit only sees immutable frames.
final class TranscriptLayoutEngine {
    private var sources: [String: TranscriptRow] = [:]
    private var models: [String: TranscriptRowModel] = [:]
    private var order: [String] = []
    private var style = TranscriptStyle()
    private var version = 0
    private var dirty = false
    private var lastUserID: String?
    private var isRunning = false
    private let layouts = NSCache<NSString, TranscriptTextLayout>()

    init() {
        layouts.countLimit = 500
        layouts.totalCostLimit = 12 * 1024 * 1024
    }

    func purge() { layouts.removeAllObjects() }

    /// Keeps the measured model of every row whose content did not change.
    func accept(_ rows: [TranscriptRow], isRunning: Bool) {
        self.isRunning = isRunning
        var ids: [String] = []
        ids.reserveCapacity(rows.count)
        for row in rows {
            ids.append(row.id)
            if sources[row.id] != row {
                sources[row.id] = row
                models.removeValue(forKey: row.id)
                layouts.removeObject(forKey: row.id as NSString)
                dirty = true
            }
        }
        if ids != order {
            let retained = Set(ids)
            for id in order where !retained.contains(id) { layouts.removeObject(forKey: id as NSString) }
            order = ids
            sources = sources.filter { retained.contains($0.key) }
            models = models.filter { retained.contains($0.key) }
            dirty = true
        }
        lastUserID = rows.last { $0.kind == .user }?.id
    }

    func build(style next: TranscriptStyle, viewport: CGRect) -> TranscriptLayoutFrame {
        if style != next {
            style = next
            models.removeAll()
            layouts.removeAllObjects()
            dirty = true
        }
        let rows = order.compactMap { id -> TranscriptRowModel? in
            if let cached = models[id] { return cached }
            guard let source = sources[id] else { return nil }
            let model = TranscriptRowModel(source, style: style)
            models[id] = model
            return model
        }
        var offsets: [CGFloat] = [0]
        var groupWidths: [String: CGFloat] = [:]
        offsets.reserveCapacity(rows.count + 1)
        for row in rows {
            offsets.append(offsets.last! + row.height)
            if let group = row.group { groupWidths[group] = max(groupWidths[group] ?? 0, row.horizontalWidth) }
        }
        if dirty {
            version += 1
            dirty = false
        }
        let shell = TranscriptLayoutFrame(version: version, rows: rows, offsets: offsets, prepared: [:], groupWidths: groupWidths,
                                          lastUserID: lastUserID, isRunning: isRunning)
        // On first open prepare the tail (or the running prompt); afterwards stay several
        // screens ahead of native deceleration. Scrolling never parses or measures text.
        let userIndex = rows.firstIndex { $0.id == lastUserID }
        let initialY = isRunning ? userIndex.map { offsets[$0] } ?? 0 : max(0, shell.height - 1800)
        let area = viewport.height > 0 ? viewport : CGRect(x: 0, y: initialY, width: style.width, height: 1800)
        var prepared: [String: TranscriptTextLayout] = [:]
        if !rows.isEmpty {
            let from = shell.index(at: max(0, area.minY - area.height * 2))
            let to = shell.index(at: area.maxY + area.height * 2)
            for index in from...max(from, to) {
                let row = rows[index]
                let key = row.id as NSString
                let layout = layouts.object(forKey: key) ?? TranscriptTextLayout(row)
                layouts.setObject(layout, forKey: key, cost: max(256, row.text.length * 32))
                prepared[row.id] = layout
            }
        }
        return TranscriptLayoutFrame(version: version, rows: rows, offsets: offsets, prepared: prepared, groupWidths: groupWidths,
                                     lastUserID: lastUserID, isRunning: isRunning)
    }
}

/// One background worker owns the projection and CoreText layout. Inputs coalesce: only
/// the newest input, style and viewport are built, and only the newest frame is applied.
final class TranscriptSession: @unchecked Sendable {
    var onFrame: (@Sendable (TranscriptLayoutFrame) -> Void)?
    private let queue = DispatchQueue(label: AppIdentity.scoped("transcript"), qos: .userInitiated)
    private let lock = NSLock()
    private var input: TranscriptInput?
    private var inputChanged = false
    private var style = TranscriptStyle()
    private var viewport = CGRect.zero
    private var relayout = false
    private var purgeLayouts = false
    private var scheduled = false
    private var stopped = false
    // Worker-only state.
    private let projector = TranscriptProjector()
    private let engine = TranscriptLayoutEngine()
    private var published = false
    #if DEBUG
    /// Bench: worker milliseconds spent per published frame.
    private(set) var lastBuildMs: Double = 0
    #endif

    func update(_ input: TranscriptInput) {
        lock.lock()
        if self.input != input {
            self.input = input
            inputChanged = true
            scheduleLocked()
        }
        lock.unlock()
    }

    func configure(style: TranscriptStyle, viewport: CGRect) {
        lock.lock()
        if self.style != style || self.viewport != viewport {
            self.style = style
            self.viewport = viewport
            relayout = true
            scheduleLocked()
        }
        lock.unlock()
    }

    func purge() {
        lock.lock()
        purgeLayouts = true
        scheduleLocked()
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    private func scheduleLocked() {
        guard !scheduled, !stopped else { return }
        scheduled = true
        queue.async { [self] in autoreleasepool { run() } }
    }

    private func run() {
        lock.lock()
        scheduled = false
        let input = inputChanged ? self.input : nil
        let style = self.style
        let viewport = self.viewport
        let relayout = self.relayout
        let purge = purgeLayouts
        inputChanged = false
        self.relayout = false
        purgeLayouts = false
        let stopped = self.stopped
        lock.unlock()
        guard !stopped else { return }
        if purge { engine.purge() }
        let start = CACurrentMediaTime()
        if let input { engine.accept(projector.rows(for: input), isRunning: input.isRunning) }
        guard style.width > 0, input != nil || relayout || (purge && published) else { return }
        let frame = engine.build(style: style, viewport: viewport)
        #if DEBUG
        lastBuildMs = (CACurrentMediaTime() - start) * 1000
        #endif
        _ = start
        published = true
        onFrame?(frame)
    }
}
