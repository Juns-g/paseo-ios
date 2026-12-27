import PaseoCore
import SwiftUI
import UIKit

/// The native transcript in SwiftUI. Inputs are the folded timeline and a few flags, so
/// list-wide agent updates never touch a long conversation.
struct TranscriptHost: UIViewRepresentable {
    let ref: AgentRef
    let model: TimelineModel
    /// This conversation's Markdown images.
    var images: TranscriptImageLoader? = nil
    let isRunning: Bool
    var pendingSend: ConversationDraft.Submission? = nil
    var modelName: String?
    var waiting: TranscriptInput.Waiting?
    var latestTurnFailed = false
    let insets: EdgeInsets
    @Binding var flipped: Set<String>
    var onError: (String) -> Void = { _ in }
    var onMetrics: (TranscriptAction.Footer) -> Void = { _ in }
    var onImage: (String) -> Void = { _ in }
    var onFirstContent: (() -> Void)?
    @AppStorage(Pref.expandWorkByDefault) private var expandByDefault = false
    @Environment(\.conversationFontSize) private var fontSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL
    @Environment(AppStore.self) private var store

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> NativeTranscriptView {
        let view = NativeTranscriptView()
        view.onFirstContent = onFirstContent
        return view
    }

    func updateUIView(_ view: NativeTranscriptView, context: Context) {
        let model = model
        let store = store
        let openURL = openURL
        view.setAppearance(fontSize: fontSize, dark: colorScheme == .dark, accent: UIColor(Color.accentColor))
        view.setInsets(top: insets.top, bottom: insets.bottom, leading: insets.leading, trailing: insets.trailing)
        view.sentAt = pendingSend?.hasEcho(in: model.buffer) == true ? .now : store.sentAt[ref]
        view.hasOlder = model.buffer.hasOlder && model.isLive
        #if DEBUG
        // Screenshots: `-PaseoScroll 0.4` (0 = top, 1 = end) once the live rows have arrived.
        if model.isLive, let value = UserDefaults.standard.object(forKey: "PaseoScroll") {
            view.debugScroll = CGFloat((value as? NSNumber)?.doubleValue ?? Double("\(value)") ?? 1)
        }
        #endif
        view.setLoadingOlder(model.isLoadingOlder)
        let ref = ref
        view.onLoadOlder = { Task { await store.loadOlder(ref) } }
        let images = images
        view.onImageNeeded = { images?.request($0) }
        view.onTap = { [flipped = $flipped, onError, onMetrics, onImage] action in
            switch action {
            case .toggle(let id):
                if flipped.wrappedValue.contains(id) { flipped.wrappedValue.remove(id) } else { flipped.wrappedValue.insert(id) }
            case .error(let text): onError(text)
            case .copy(let text): UIPasteboard.general.string = text
            case .metrics(let footer): onMetrics(footer)
            case .link(let url): openURL(url)
            case .image(let source):
                if case .ready? = images?.states[source] { onImage(source) } else { images?.retry(source) }
            }
        }
        view.onSelection = { [weak view] id in
            view?.presentSelection(TranscriptSelection(title: "选择文本", date: nil, text: Self.text(for: id, in: model)))
        }
        let menus = TranscriptMenus.Context(ref: ref, timeline: model, store: store, images: images, view: view)
        view.onMenu = { row in TranscriptMenus.menu(for: row, in: menus) }
        var input = TranscriptInput(
            items: model.items(isLatestTurnOpen: isRunning), isRunning: isRunning, openByDefault: openByDefault,
            flipped: flipped, model: modelName, waiting: waiting, error: model.error,
            // Whole seconds, so unrelated SwiftUI updates within a second don't re-project.
            now: (Date().timeIntervalSince1970).rounded(.down) * 1000, latestTurnFailed: latestTurnFailed)
        // Reading the states here re-renders this view (and re-projects) as each image loads.
        input.images = images?.states ?? [:]
        view.update(input)
    }

    static func dismantleUIView(_ view: NativeTranscriptView, coordinator: Coordinator) {
        view.setActive(false)
    }

    final class Coordinator {}

    private var openByDefault: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "PaseoExpandWork") { return true }
        #endif
        return expandByDefault
    }

    /// The whole message behind a transcript row (its source timeline row), for the selectable-text sheet.
    static func text(for source: String, in model: TimelineModel) -> String {
        guard let row = model.buffer.rows.last(where: { $0.id == source }) else { return "" }
        if let tool = row.tool { return [tool.summary, tool.detail].filter { !$0.isEmpty }.joined(separator: "\n\n") }
        return row.text
    }
}

#if DEBUG
/// On-device transcript benchmark, DEBUG only, read-only: `-PaseoOpen agent:<id> -PaseoBench YES`
/// (add `-PaseoTranscript legacy` for the SwiftUI transcript). Measures time to first content,
/// a scripted fling through the loaded history, and a local simulated stream (a built-in
/// Markdown sample, never sent anywhere), then writes Documents/bench-<renderer>.json.
@MainActor @Observable
final class TranscriptBench {
    static let shared = TranscriptBench()
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "PaseoBench") }
    static var renderer: String { UserDefaults.standard.string(forKey: "PaseoTranscript") ?? "native" }

    /// While streaming, the conversation shows this model instead of the live one.
    private(set) var override: TimelineModel?
    @ObservationIgnored private var openedAt: CFTimeInterval = 0
    @ObservationIgnored private var firstContentMs: Double?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var result: [String: Any] = [:]

    func opened() {
        guard Self.isEnabled, openedAt == 0 else { return }
        openedAt = CACurrentMediaTime()
    }

    /// `-PaseoSimulateSend YES`: once the thread shows, append a local prompt as if just sent
    /// (never sent anywhere) and keep the turn "running", to check where a sent prompt anchors.
    static var simulatesSend: Bool { UserDefaults.standard.bool(forKey: "PaseoSimulateSend") }

    func firstContent(model: TimelineModel, markSent: (@MainActor () -> Void)? = nil) {
        // `-PaseoMenuSample YES` (context-menu screenshots): a local prompt and a reply with a code block,
        // shown only on this device, never sent.
        if UserDefaults.standard.bool(forKey: "PaseoMenuSample"), !started {
            started = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                let seq = (model.buffer.rows.last?.seq ?? 0) + 2
                let now = Date().timeIntervalSince1970 * 1000
                let prompt = TimelineRow(id: "menu-sample-prompt", seq: seq, kind: .user,
                                         text: "把会话页换成原生渲染，顺便给我看一下核心调用。", time: now, messageId: "menu-sample")
                let reply = TimelineRow(id: "menu-sample-reply", seq: seq + 1, kind: .assistant,
                                        text: String(Self.sample.prefix(Self.sample.count / 4)), time: now)
                override = TimelineModel.bench(agentId: model.agentId, rows: model.buffer.rows + [prompt, reply])
            }
            return
        }
        if Self.simulatesSend, !started {
            started = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                markSent?()
                let seq = (model.buffer.rows.last?.seq ?? 0) + 2
                let prompt = TimelineRow(id: "simulated-send", seq: seq, kind: .user,
                                         text: "（模拟发送：只在本机显示，用于检查发送后的锚定位置）",
                                         time: Date().timeIntervalSince1970 * 1000)
                override = TimelineModel.bench(agentId: model.agentId, rows: model.buffer.rows + [prompt])
            }
            return
        }
        guard Self.isEnabled, firstContentMs == nil, openedAt > 0 else { return }
        firstContentMs = (CACurrentMediaTime() - openedAt) * 1000
        guard !started else { return }
        started = true
        Task { await run(model: model) }
    }

    private func run(model: TimelineModel) async {
        // Let the live tail arrive and settle first.
        try? await Task.sleep(for: .seconds(3))
        result["renderer"] = Self.renderer
        result["firstContentMs"] = firstContentMs.map { ($0 * 10).rounded() / 10 }
        result["rows"] = model.buffer.rows.count
        result["scroll"] = await measure(seconds: 4) { [weak self] progress in self?.fling(progress) }
        // Simulated stream: a growing reply appended to a detached copy of the conversation.
        let rows = model.buffer.rows
        let last = rows.last
        let seq = (last?.seq ?? 0) + 2
        let prompt = TimelineRow(id: "bench-user", seq: seq, kind: .user, text: "bench", time: Date().timeIntervalSince1970 * 1000)
        let bench = TimelineModel.bench(agentId: model.agentId, rows: rows + [prompt])
        override = bench
        try? await Task.sleep(for: .milliseconds(600))
        scrollToEnd()
        let sample = Self.sample
        var length = 0
        var lastUpdate = -1.0
        let started = Date().timeIntervalSince1970 * 1000
        result["stream"] = await measure(seconds: 5) { progress in
            // A batch of 12 characters every 50 ms (240/s), like a fast model.
            let now = progress * 5
            guard now - lastUpdate >= 0.05, length < sample.count else { return }
            lastUpdate = now
            length = min(sample.count, length + 12)
            let text = String(sample.prefix(length))
            bench.benchUpsert(TimelineRow(id: "bench-reply", seq: seq + 1, kind: .assistant, text: text, time: started))
        }
        result["streamChars"] = length
        write()
    }

    // MARK: Measuring

    private func measure(seconds: Double, step: @escaping (Double) -> Void) async -> [String: Double] {
        await withCheckedContinuation { continuation in
            let probe = FrameProbe(duration: seconds, step: step) { continuation.resume(returning: $0) }
            probe.start()
        }
    }

    private func scrollView() -> UIScrollView? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        var best: UIScrollView?
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.bounds.height > 300, scroll.contentSize.height > (best?.contentSize.height ?? 0),
               !(scroll is UITextView), scroll.alwaysBounceVertical || scroll.contentSize.height > scroll.bounds.height {
                best = scroll
            }
            view.subviews.forEach(visit)
        }
        windows.forEach(visit)
        return best
    }

    @ObservationIgnored private var flingStart: CGFloat?

    /// Bottom → top → bottom over the measuring window, as a long fling each way.
    private func fling(_ progress: Double) {
        guard let scroll = scrollView() else { return }
        let end = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        let start = -scroll.adjustedContentInset.top
        let phase = (1 - cos(progress * 2 * .pi)) / 2 // 0 → 1 → 0
        let y = end - (end - start) * phase
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
    }

    private func scrollToEnd() {
        guard let scroll = scrollView() else { return }
        let end = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
    }

    private func write() {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("bench-\(Self.renderer).json")
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
        override = nil
    }

    /// Mixed Chinese/English Markdown, typical of a coding agent's reply.
    static let sample: String = {
        let block = """
        ## 改动概览

        这次把会话页的渲染换成了原生 UIKit 实现，**只测量变化的行**，滚动时不再重新排版。主要改动：

        - `TranscriptProjector` 把折叠后的时间线投影成行，行 id 在流式追加时保持不变；
        - `TranscriptLayoutEngine` 在后台队列里用 CoreText 预先排版视口附近的行；
        - `NativeTranscriptView` 只挂载可见行，复用池最多 40 个。

        ```swift
        let rows = projector.rows(for: input)
        engine.accept(rows, isRunning: input.isRunning)
        let frame = engine.build(style: style, viewport: viewport)
        ```

        | 指标 | 之前 | 之后 |
        | --- | --- | --- |
        | 首屏 | SwiftUI | UIKit |

        Next, I verified the build and ran the tests; everything passes. The remaining work is the live check with a real stream, which needs the daemon.

        """
        return String(repeating: block, count: 4)
    }()
}

/// Counts frames and hitches with a display link while `step` drives the scenario.
@MainActor
private final class FrameProbe: NSObject {
    private let duration: Double
    private let step: (Double) -> Void
    private let done: ([String: Double]) -> Void
    private var link: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var last: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var expected: [Double] = []
    private var retainSelf: FrameProbe?

    init(duration: Double, step: @escaping (Double) -> Void, done: @escaping ([String: Double]) -> Void) {
        self.duration = duration
        self.step = step
        self.done = done
    }

    func start() {
        retainSelf = self
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if startTime == 0 {
            startTime = link.timestamp
            last = link.timestamp
        } else {
            intervals.append((link.timestamp - last) * 1000)
            expected.append((link.targetTimestamp - link.timestamp) * 1000)
            last = link.timestamp
        }
        let progress = (link.timestamp - startTime) / duration
        if progress >= 1 {
            link.invalidate()
            finish()
            return
        }
        step(progress)
    }

    private func finish() {
        let nominal = expected.sorted().dropFirst(expected.count / 2).first ?? 8.33
        let hitches = intervals.filter { $0 > nominal * 1.5 }
        let hitchMs = intervals.reduce(0) { $0 + max(0, $1 - nominal) }
        let sorted = intervals.sorted()
        func round(_ value: Double) -> Double { (value * 10).rounded() / 10 }
        done([
            "frames": Double(intervals.count),
            "nominalFrameMs": round(nominal),
            "hitches": Double(hitches.count),
            "hitchMsPerSecond": round(hitchMs / duration),
            "maxFrameMs": round(sorted.last ?? 0),
            "p95FrameMs": round(sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * 0.95)]),
            "p99FrameMs": round(sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * 0.99)]),
        ])
        retainSelf = nil
    }
}
#endif
