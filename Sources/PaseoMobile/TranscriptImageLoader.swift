// Loading follows paseo/packages/app/src/components/markdown/images.ts and assistant-image/file-acquisition.ts
// (Apache-2.0, Copyright (c) 2025-present Mohamed Boudra): host files through the daemon's read-only file
// read, URLs and data: as they are; only images are shown.
import ImageIO
import PaseoCore
import SwiftUI
import UIKit

/// Thumbnails, sizes and recent bytes of transcript images, by host + path (or URL), shared by every
/// conversation. Bounded: thumbnails 64 MB, bytes 48 MB; sizes are a few numbers each.
@MainActor
final class TranscriptImageCache {
    static let shared = TranscriptImageCache()

    private let thumbnails = NSCache<NSString, UIImage>()
    private let bytes = NSCache<NSString, NSData>()
    private var sizes: [String: CGSize] = [:]
    private var waiters: [String: [(UIImage) -> Void]] = [:]

    private init() {
        thumbnails.totalCostLimit = 64 * 1024 * 1024
        thumbnails.countLimit = 300
        bytes.totalCostLimit = 48 * 1024 * 1024
    }

    func thumbnail(_ key: String) -> UIImage? { thumbnails.object(forKey: key as NSString) }
    func size(_ key: String) -> CGSize? { sizes[key] }
    func data(_ key: String) -> Data? { bytes.object(forKey: key as NSString) as Data? }

    func store(_ key: String, thumbnail: UIImage, size: CGSize, data: Data) {
        let pixels = Int(thumbnail.size.width * thumbnail.scale * thumbnail.size.height * thumbnail.scale)
        thumbnails.setObject(thumbnail, forKey: key as NSString, cost: pixels * 4)
        bytes.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        if sizes.count > 4000 { sizes.removeAll() }
        sizes[key] = size
        for waiter in waiters.removeValue(forKey: key) ?? [] { waiter(thumbnail) }
    }

    /// A row whose thumbnail was evicted is told when it is back.
    func whenStored(_ key: String, _ waiter: @escaping (UIImage) -> Void) {
        waiters[key, default: []].append(waiter)
    }
}

enum TranscriptImageDecoder {
    struct Decoded: @unchecked Sendable {
        let image: CGImage
        let width: Int
        let height: Int
    }

    /// The pixel size (upright) and a thumbnail no larger than `box` pixels, without decoding the full image.
    nonisolated static func thumbnail(_ data: Data, box: CGSize) -> Decoded? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var width = properties[kCGImagePropertyPixelWidth] as? Int,
              var height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        if let orientation = properties[kCGImagePropertyOrientation] as? UInt32, orientation >= 5 { swap(&width, &height) }
        let fit = min(1, box.width / CGFloat(width), box.height / CGFloat(height))
        let longest = max(1, Int(ceil(CGFloat(max(width, height)) * fit)))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return Decoded(image: image, width: width, height: height)
    }
}

/// One conversation's Markdown images: resolves each source against the agent's directory, reads it
/// (read-only) when its row first shows, and publishes how far each has got for the transcript.
@Observable @MainActor
final class TranscriptImageLoader {
    /// By source as written; absent means not asked for yet.
    private(set) var states: [String: TranscriptImageState] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []
    /// Asked for while the host was offline; read once it's back.
    @ObservationIgnored private var waiting: Set<String> = []
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var ref: AgentRef?

    /// Thumbnails fit the readable column (760 pt) and the row's 360 pt cap at 3×.
    private static let thumbnailBox = CGSize(width: 760 * 3, height: 360 * 3)

    func attach(store: AppStore, ref: AgentRef) {
        self.store = store
        self.ref = ref
    }

    private var cwd: String? { ref.flatMap { store?.agent($0)?.cwd } }

    /// A row with this image is on screen.
    func request(_ source: String) {
        guard let store, let ref else { return }
        if case .ready(let key, _, _)? = states[source] {
            // Evicted since: read again quietly; the row keeps its size.
            if TranscriptImageCache.shared.thumbnail(key) == nil { load(source, quietly: true) }
            return
        }
        guard states[source] == nil, !inFlight.contains(source) else { return }
        guard let resolution = ImageSource.resolve(source, cwd: cwd) else {
            states[source] = .failed(TranscriptImageText.unavailable(ImageSource.fileName(source)))
            return
        }
        let key = Self.key(resolution, source: source, host: ref.hostID)
        if let size = TranscriptImageCache.shared.size(key), TranscriptImageCache.shared.thumbnail(key) != nil {
            states[source] = .ready(key: key, width: size.width, height: size.height)
            return
        }
        if case .file = resolution, store.sessions[ref.hostID]?.connection != .connected {
            waiting.insert(source)
            return
        }
        load(source, quietly: false)
    }

    /// Tapped after a failure.
    func retry(_ source: String) {
        states[source] = nil
        request(source)
    }

    /// The host is connected again.
    func resume() {
        let pending = waiting
        waiting.removeAll()
        for source in pending { request(source) }
    }

    /// The image's bytes, for the full-screen view and sharing (from the cache, else read again).
    func data(for source: String) async throws -> Data {
        guard let ref, let resolution = ImageSource.resolve(source, cwd: cwd) else {
            throw BridgeError.runtime(TranscriptImageText.unavailable(ImageSource.fileName(source)))
        }
        let key = Self.key(resolution, source: source, host: ref.hostID)
        if let data = TranscriptImageCache.shared.data(key) { return data }
        return try await fetch(resolution, source: source)
    }

    private func load(_ source: String, quietly: Bool) {
        guard let ref, !inFlight.contains(source), let resolution = ImageSource.resolve(source, cwd: cwd) else { return }
        let key = Self.key(resolution, source: source, host: ref.hostID)
        inFlight.insert(source)
        Task {
            defer { inFlight.remove(source) }
            let name = ImageSource.fileName(source)
            do {
                let data = try await fetch(resolution, source: source)
                let box = Self.thumbnailBox
                let decoded = await Task.detached(priority: .userInitiated) { TranscriptImageDecoder.thumbnail(data, box: box) }.value
                guard let decoded else {
                    if !quietly { states[source] = .failed(TranscriptImageText.unavailable(name)) }
                    return
                }
                let size = CGSize(width: decoded.width, height: decoded.height)
                TranscriptImageCache.shared.store(key, thumbnail: UIImage(cgImage: decoded.image), size: size, data: data)
                states[source] = .ready(key: key, width: size.width, height: size.height)
            } catch ImageFetchError.tooLarge(let bytes) {
                states[source] = .failed(TranscriptImageText.tooLarge(name, bytes: bytes))
            } catch {
                if !quietly { states[source] = .failed(TranscriptImageText.unavailable(name)) }
            }
        }
    }

    private enum ImageFetchError: Error { case tooLarge(Int?) }

    private func fetch(_ resolution: ImageSource.Resolution, source: String) async throws -> Data {
        switch resolution {
        case .inline(let data, _):
            return data
        case .remote(let url):
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
            if data.count > ImageSource.maxBytes { throw ImageFetchError.tooLarge(data.count) }
            return data
        case .file(let cwd, let path):
            guard let store, let ref else { throw BridgeError.runtime("未连接") }
            do {
                return try await store.readImage(on: ref.hostID, cwd: cwd, path: path)
            } catch {
                // The daemon's read stops at the limit and only says so; its listing has the size.
                guard String(describing: error).localizedCaseInsensitiveContains("too large") else { throw error }
                throw ImageFetchError.tooLarge(await store.fileSize(on: ref.hostID, cwd: cwd, path: path))
            }
        }
    }

    private static func key(_ resolution: ImageSource.Resolution, source: String, host: UUID) -> String {
        switch resolution {
        case .file(let cwd, let path): "\(host.uuidString)|\(cwd)|\(path)"
        case .remote(let url): url.absoluteString
        case .inline: source
        }
    }
}

// MARK: - Full screen

/// An image full screen, as Photos shows one: it fits below the top bar, pinch or double-tap zooms, a
/// single tap hides the bars (and the status bar) for a black full-screen image, and the share sheet
/// saves or copies its file.
struct TranscriptImageViewer: View {
    let source: String
    let loader: TranscriptImageLoader
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var file: URL?
    @State private var failure: String?
    @State private var chromeHidden = false
    /// The area the bars leave free (the safe area), in global coordinates.
    @State private var freeArea: CGRect?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Color.clear
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { freeArea = $0 }
                if let image {
                    GeometryReader { proxy in
                        ZoomableImage(image: image, insets: insets(in: proxy.frame(in: .global))) {
                            withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
                        }
                    }
                    .ignoresSafeArea()
                } else if let failure {
                    Label(failure, systemImage: "photo").foregroundStyle(.secondary)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .navigationTitle(ImageSource.fileName(source))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar(chromeHidden ? .hidden : .visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } }
                if let file {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: file) { Label("分享", systemImage: "square.and.arrow.up") }
                    }
                }
            }
        }
        .statusBarHidden(chromeHidden)
        .preferredColorScheme(.dark)
        .task { await open() }
    }

    /// What the bars cover of the full screen `screen`; nothing once they are hidden.
    private func insets(in screen: CGRect) -> UIEdgeInsets {
        guard !chromeHidden, let free = freeArea, screen.width > 0 else { return .zero }
        return UIEdgeInsets(top: max(0, free.minY - screen.minY), left: max(0, free.minX - screen.minX),
                            bottom: max(0, screen.maxY - free.maxY), right: max(0, screen.maxX - free.maxX))
    }

    private func open() async {
        do {
            let data = try await loader.data(for: source)
            let decoded = await Task.detached(priority: .userInitiated) {
                TranscriptImageDecoder.thumbnail(data, box: CGSize(width: 4096, height: 4096))
            }.value
            guard let decoded else { throw CocoaError(.fileReadCorruptFile) }
            image = UIImage(cgImage: decoded.image)
            file = try Self.shareable(data, name: ImageSource.fileName(source))
        } catch {
            failure = TranscriptImageText.unavailable(ImageSource.fileName(source))
        }
    }

    /// The bytes as a named file, so the share sheet offers 存储图像 and 拷贝.
    private static func shareable(_ data: Data, name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "paseo-images", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name.contains(".") ? name : name + ".png")
        try data.write(to: url, options: .atomic)
        return url
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    /// What the bars cover; the image fits inside the rest at zoom 1.
    let insets: UIEdgeInsets
    let onTap: () -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.onTap = onTap
        view.setImage(image)
        view.setFitInsets(insets, animated: context.transaction.animation != nil)
    }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        var onTap: (() -> Void)?
        private let imageView = UIImageView()
        private var fitInsets = UIEdgeInsets.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            decelerationRate = .fast
            imageView.contentMode = .scaleAspectFit
            addSubview(imageView)
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
            doubleTap.numberOfTapsRequired = 2
            addGestureRecognizer(doubleTap)
            // A single tap waits until it can't be a double tap, as in Photos.
            let singleTap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            singleTap.require(toFail: doubleTap)
            addGestureRecognizer(singleTap)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        func setImage(_ image: UIImage) {
            guard imageView.image !== image else { return }
            imageView.image = image
            zoomScale = 1
            setNeedsLayout()
        }

        /// The bars came or went: refit at zoom 1 (with their animation); zoomed in, only re-centre.
        func setFitInsets(_ insets: UIEdgeInsets, animated: Bool) {
            guard insets != fitInsets else { return }
            fitInsets = insets
            setNeedsLayout()
            if animated, window != nil {
                UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState]) { self.layoutIfNeeded() }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let image = imageView.image, bounds.width > 0, bounds.height > 0, zoomScale == 1 else { return center() }
            let fit = ImageFit.scale(image: image.size, viewport: bounds.size, top: fitInsets.top, left: fitInsets.left,
                                     bottom: fitInsets.bottom, right: fitInsets.right)
            imageView.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * fit, height: image.size.height * fit))
            contentSize = imageView.frame.size
            maximumZoomScale = max(4, 1 / fit)
            center()
        }

        private func center() {
            let top = ImageFit.leadingInset(content: contentSize.height, viewport: bounds.height, start: fitInsets.top, end: fitInsets.bottom)
            let left = ImageFit.leadingInset(content: contentSize.width, viewport: bounds.width, start: fitInsets.left, end: fitInsets.right)
            contentInset = UIEdgeInsets(
                top: top, left: left,
                bottom: ImageFit.trailingInset(content: contentSize.height, viewport: bounds.height, leading: top),
                right: ImageFit.trailingInset(content: contentSize.width, viewport: bounds.width, leading: left))
            // At zoom 1 nothing scrolls: the image rests exactly in the free area.
            if zoomScale == 1 { contentOffset = CGPoint(x: -left, y: -top) }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

        @objc private func tapped() { onTap?() }

        @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
            if zoomScale > 1 {
                setZoomScale(1, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let scale = min(maximumZoomScale, 2.5)
                let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
                zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}
