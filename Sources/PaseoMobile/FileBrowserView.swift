import PaseoCore
import QuickLook
import SwiftUI
import UIKit

/// The workspace's files, read only: folders load as they are opened; text, code and images
/// preview inline; anything else opens in Quick Look or the share sheet.
struct FileBrowserView: View {
    let place: WorkspacePlace
    @Environment(AppStore.self) private var store
    @State private var path: [FileRoute] = []
    @State private var listings = DirectoryCache()

    var body: some View {
        NavigationStack(path: $path) {
            DirectoryView(place: place, folder: FilePath.root, listings: listings, onCrumb: open(crumb:))
                .toolsChrome(title: "文件", place: place)
                .navigationDestination(for: FileRoute.self) { route in
                    switch route {
                    case .folder(let folder):
                        DirectoryView(place: place, folder: folder, listings: listings, onCrumb: open(crumb:))
                    case .file(let entry):
                        FilePreviewView(place: place, entry: entry)
                    }
                }
        }
        .task(id: store.sessions[place.hostID]?.connection == .connected) {
            listings.session = store.sessions[place.hostID]
        }
    }

    /// A breadcrumb jumps back up to that folder.
    private func open(crumb: String) {
        let crumb = FilePath.normalized(crumb)
        if crumb == FilePath.root {
            path = []
        } else if let index = path.firstIndex(of: .folder(crumb)) {
            path = Array(path[...index])
        }
    }
}

enum FileRoute: Hashable {
    case folder(String)
    case file(FileEntry)
}

/// Directory listings by folder, kept while the browser is open so going back is instant.
@Observable @MainActor
final class DirectoryCache {
    enum Listing { case loaded([FileEntry]), failed(String) }
    var listings: [String: Listing] = [:]
    @ObservationIgnored weak var session: HostSession?

    func load(_ folder: String, cwd: String) async {
        guard let session else { return }
        do {
            let listing = try await session.listDirectory(cwd: cwd, path: folder)
            listings[folder] = .loaded(FileEntry.sorted(listing.entries))
        } catch {
            listings[folder] = .failed(error.localizedDescription)
        }
    }
}

private struct DirectoryView: View {
    let place: WorkspacePlace
    let folder: String
    let listings: DirectoryCache
    let onCrumb: (String) -> Void
    @Environment(AppStore.self) private var store

    private var isConnected: Bool { store.sessions[place.hostID]?.connection == .connected }

    var body: some View {
        titled
            // Rows scroll under the trail, as under the bar. The root needs none: its workspace is
            // in the title's subtitle.
            .safeAreaBar(edge: .top, spacing: 0) {
                if folder != FilePath.root { breadcrumb }
            }
            .task(id: isConnected) {
                if isConnected, listings.listings[folder] == nil {
                    listings.session = store.sessions[place.hostID]
                    await listings.load(folder, cwd: place.cwd)
                }
            }
    }

    /// The root's title is the tab's own (`toolsChrome`, large); a folder's is its name, inline.
    @ViewBuilder
    private var titled: some View {
        if folder == FilePath.root {
            content
        } else {
            content
                .navigationTitle(FilePath.name(of: folder))
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch listings.listings[folder] {
        case .loaded(let entries):
            if entries.isEmpty {
                ContentUnavailableView("空文件夹", systemImage: "folder", description: Text("这个文件夹里没有文件。"))
            } else {
                List(entries) { entry in
                    NavigationLink(value: entry.isDirectory ? FileRoute.folder(entry.path) : FileRoute.file(entry)) {
                        FileRow(entry: entry)
                    }
                    .contextMenu {
                        Button("复制路径", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = FilePath.absolute(entry.path, in: place.cwd)
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable { await listings.load(folder, cwd: place.cwd) }
                .debugAutoScroll(top: entries.first?.id, bottom: entries.last?.id)
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("无法读取文件夹", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("重试") { Task { await listings.load(folder, cwd: place.cwd) } }.buttonStyle(.glass)
            }
        case nil:
            if isConnected {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("主机未连接", systemImage: "wifi.slash")
                } description: {
                    Text("连上主机后会列出这个文件夹。")
                } actions: {
                    Button("重新连接") { store.sessions[place.hostID]?.reconnectIfNeeded() }
                        .buttonStyle(.glassProminent)
                }
            }
        }
    }

    private var breadcrumb: some View {
        let trail = Breadcrumb.trail(for: folder, rootTitle: FilePath.name(of: place.cwd))
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(trail.enumerated()), id: \.element.path) { index, crumb in
                        if index > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary) }
                        let isLast = index == trail.count - 1
                        Button(crumb.title) { onCrumb(crumb.path) }
                            .font(.footnote.weight(isLast ? .semibold : .regular))
                            .foregroundStyle(isLast ? .primary : .secondary)
                            .disabled(isLast)
                            .id(crumb.path)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .onAppear { proxy.scrollTo(trail.last?.path, anchor: .trailing) }
        }
    }
}

private struct FileRow: View {
    let entry: FileEntry

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(entry.isDirectory ? Color.accentColor : .secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var icon: String {
        if entry.isDirectory { return "folder.fill" }
        switch FilePreviewKind.classify(entry.name) {
        case .text: return "doc.text"
        case .image: return "photo"
        case .other: return "doc"
        }
    }

    private var detail: String {
        // A folder's size is its directory record's, which means nothing to a reader.
        var parts: [String] = []
        if !entry.isDirectory, let size = entry.size { parts.append(ByteCount.format(size)) }
        if let modified = entry.modified { parts.append(FileDate.format(modified)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Preview

private struct FilePreviewView: View {
    let place: WorkspacePlace
    let entry: FileEntry
    @Environment(AppStore.self) private var store
    @State private var text: String?
    @State private var truncated = false
    @State private var image: UIImage?
    @State private var failure: String?
    @State private var loading = false
    /// The downloaded copy, for Quick Look and sharing.
    @State private var localFile: URL?
    @State private var quickLook: URL?
    @State private var downloading = false

    private var kind: FilePreviewKind { FilePreviewKind.classify(entry.name) }
    private var session: HostSession? { store.sessions[place.hostID] }

    var body: some View {
        content
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if let localFile {
                        ShareLink(item: localFile) { Label("分享", systemImage: "square.and.arrow.up") }
                    } else {
                        Button("分享", systemImage: "square.and.arrow.up") { Task { await download() } }
                            .disabled(downloading)
                    }
                }
            }
            .quickLookPreview($quickLook)
            .task { await load() }
            .onDisappear {
                if let localFile { try? FileManager.default.removeItem(at: localFile.deletingLastPathComponent()) }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let failure {
            ContentUnavailableView {
                Label("无法预览", systemImage: "exclamationmark.triangle")
            } description: {
                Text(failure)
            } actions: {
                Button("用快速查看打开") { Task { await openQuickLook() } }.buttonStyle(.glass).disabled(downloading)
            }
        } else if let text {
            VStack(spacing: 0) {
                if truncated {
                    Text("只显示前 \(ByteCount.format(FilePreviewKind.textLimit))")
                        .font(.caption).foregroundStyle(.secondary).padding(6)
                }
                CodeTextView(text: text)
            }
        } else if let image {
            ScrollView([.horizontal, .vertical]) {
                Image(uiImage: image).resizable().scaledToFit()
                    .containerRelativeFrame([.horizontal, .vertical])
            }
            .background(Color(.secondarySystemBackground))
        } else if kind == .other || tooLarge {
            otherFile
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var tooLarge: Bool {
        guard let size = entry.size else { return false }
        return kind == .text ? size > FilePreviewKind.textLimit * 8 : kind == .image && size > FilePreviewKind.imageLimit
    }

    private var otherFile: some View {
        ContentUnavailableView {
            Label(entry.name, systemImage: "doc")
        } description: {
            Text([entry.size.map(ByteCount.format), entry.modified.map { FileDate.format($0) }]
                .compactMap { $0 }.joined(separator: " · "))
        } actions: {
            Button {
                Task { await openQuickLook() }
            } label: {
                if downloading { ProgressView() } else { Text("用快速查看打开") }
            }
            .buttonStyle(.glassProminent)
            .disabled(downloading)
        }
    }

    private func load() async {
        guard !loading, text == nil, image == nil, let session else { return }
        guard kind != .other, !tooLarge else { return }
        loading = true
        defer { loading = false }
        do {
            switch kind {
            case .text:
                // A long log is still worth reading: past the cap, read the head through a download.
                if let size = entry.size, size > FilePreviewKind.textLimit {
                    let url = try await fetch()
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let head = try handle.read(upToCount: FilePreviewKind.textLimit) ?? Data()
                    text = String(decoding: head, as: UTF8.self)
                    truncated = true
                } else {
                    let file = try await session.readFile(cwd: place.cwd, path: entry.path, maxBytes: FilePreviewKind.textLimit)
                    text = String(decoding: file.data, as: UTF8.self)
                }
            case .image:
                let file = try await session.readFile(cwd: place.cwd, path: entry.path, maxBytes: FilePreviewKind.imageLimit)
                guard let decoded = UIImage(data: file.data) else { throw BridgeError.runtime("无法解码图片") }
                image = decoded
            case .other:
                break
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func openQuickLook() async {
        if let url = await download() { quickLook = url }
    }

    @discardableResult
    private func download() async -> URL? {
        if let localFile { return localFile }
        downloading = true
        defer { downloading = false }
        do {
            return try await fetch()
        } catch {
            failure = error.localizedDescription
            return nil
        }
    }

    /// A local copy: the daemon's HTTP download on a direct route, else (or if that fails) the
    /// socket read, capped.
    private func fetch() async throws -> URL {
        if let localFile { return localFile }
        guard let session else { throw BridgeError.runtime("这台主机未启用") }
        let folder = FileManager.default.temporaryDirectory.appending(path: "paseo-files/\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = try await session.downloadToken(cwd: place.cwd, path: entry.path)
        let target = folder.appending(path: link.fileName ?? entry.name)
        if let url = link.url.flatMap(URL.init(string:)),
           let result = try? await URLSession.shared.download(from: url),
           (result.1 as? HTTPURLResponse)?.statusCode == 200 {
            try FileManager.default.moveItem(at: result.0, to: target)
        } else {
            let size = link.size ?? entry.size ?? 0
            if size > FilePreviewKind.socketDownloadLimit {
                throw BridgeError.runtime("文件太大（\(ByteCount.format(size))），通过中继最多下载 \(ByteCount.format(FilePreviewKind.socketDownloadLimit))")
            }
            let file = try await session.readFile(cwd: place.cwd, path: entry.path, maxBytes: FilePreviewKind.socketDownloadLimit)
            try file.data.write(to: target)
        }
        localFile = target
        return target
    }
}

/// Monospaced, selectable, read-only text; UITextView keeps a long file smooth.
private struct CodeTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = UIFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 24, right: 10)
        view.alwaysBounceVertical = true
        view.dataDetectorTypes = []
        view.smartQuotesType = .no
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
    }
}
