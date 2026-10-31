// Source resolution follows paseo/packages/app/src/components/markdown/image-source.ts,
// utils/assistant-image-source.ts and file-explorer/preview-target.ts (Apache-2.0, Copyright (c)
// 2025-present Mohamed Boudra): URLs and data: are used as-is; ~, absolute and relative paths (against the
// agent's cwd) are read from the host through the daemon's read-only file read.
import Foundation

/// An image in an assistant message, drawn as its own transcript row.
public struct TranscriptImage: Hashable, Sendable {
    /// The Markdown destination as written ("file:///…/shot.png", "~/a.png", "https://…").
    public var source: String
    public var alt: String
    public var state: TranscriptImageState = .loading

    public init(source: String, alt: String, state: TranscriptImageState = .loading) {
        self.source = source
        self.alt = alt
        self.state = state
    }
}

public enum TranscriptImageState: Hashable, Sendable {
    /// Not read yet: a fixed-height placeholder with a spinner.
    case loading
    /// Decoded; `key` finds its thumbnail, `width`/`height` are its pixels, so the row's height is final.
    case ready(key: String, width: Double, height: Double)
    /// The one line the row shows instead ("图片无法加载 · shot.png").
    case failed(String)
}

public enum ImageSource {
    public enum Resolution: Equatable, Sendable {
        case remote(URL)
        case inline(Data, mime: String)
        /// A host file, read with the daemon's file read: `cwd` is the agent's directory when the file is
        /// inside it, "~" for home paths, else the filesystem root, as the official preview target picks.
        case file(cwd: String, path: String)
    }

    /// The largest image read from a host or the web.
    public static let maxBytes = 20 * 1024 * 1024

    public static func resolve(_ source: String, cwd: String?) -> Resolution? {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return nil }
        let lower = source.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: source).map(Resolution.remote)
        }
        if lower.hasPrefix("data:") { return inline(source) }

        guard let path = localPath(source) else { return nil }
        let root = cwd.flatMap { $0.hasPrefix("/") ? normalized($0) : nil }
        if path == "~" || path.hasPrefix("~/") {
            return .file(cwd: "~", path: "~/" + segments(String(path.dropFirst(path == "~" ? 1 : 2))).joined(separator: "/"))
        }
        if path.hasPrefix("/") {
            let absolute = normalized(path)
            if let root, root != "/", absolute == root || absolute.hasPrefix(root + "/") {
                return .file(cwd: root, path: absolute)
            }
            return .file(cwd: "/", path: absolute)
        }
        // Relative to the agent's directory; ".." may climb out of it, onto the filesystem root.
        guard let root else { return nil }
        let absolute = normalized(root + "/" + path)
        return absolute == root || absolute.hasPrefix(root == "/" ? "/" : root + "/")
            ? .file(cwd: root, path: absolute) : .file(cwd: "/", path: absolute)
    }

    /// The name a row or the viewer shows: the file's name, the URL's last part, or "图片".
    public static func fileName(_ source: String) -> String {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.lowercased().hasPrefix("data:") { return "图片" }
        let path: String
        if let url = URL(string: source), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            path = url.path.isEmpty ? (url.host ?? "") : url.path
        } else {
            path = localPath(source) ?? source
        }
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        return name.isEmpty ? "图片" : name
    }

    /// file:// URLs and percent-encoded Markdown paths become plain paths; query and fragment go.
    static func localPath(_ source: String) -> String? {
        if source.lowercased().hasPrefix("file://") {
            guard let url = URL(string: source) else { return nil }
            let path = url.path(percentEncoded: false)
            return path.isEmpty ? nil : path
        }
        let bare = source.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? ""
        let decoded = bare.removingPercentEncoding ?? bare
        return decoded.isEmpty ? nil : decoded
    }

    private static func inline(_ source: String) -> Resolution? {
        guard let comma = source.firstIndex(of: ",") else { return nil }
        let header = source[source.index(source.startIndex, offsetBy: 5)..<comma]
        let payload = String(source[source.index(after: comma)...])
        let parts = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let mime = parts.first.flatMap { $0.isEmpty ? nil : $0 } ?? "application/octet-stream"
        let data = parts.contains { $0.lowercased() == "base64" }
            ? Data(base64Encoded: payload.filter { !$0.isWhitespace }, options: .ignoreUnknownCharacters)
            : payload.removingPercentEncoding.map { Data($0.utf8) }
        return data.map { .inline($0, mime: mime) }
    }

    private static func segments(_ path: String) -> [String] {
        var result: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !result.isEmpty { result.removeLast() }
            default: result.append(String(part))
            }
        }
        return result
    }

    private static func normalized(_ absolute: String) -> String {
        "/" + segments(absolute).joined(separator: "/")
    }
}

/// What an image row says when it can't show the picture.
public enum TranscriptImageText {
    public static func unavailable(_ name: String) -> String { "图片无法加载 · \(name)" }

    public static func tooLarge(_ name: String, bytes: Int?) -> String {
        guard let bytes else { return "图片过大，无法加载 · \(name)" }
        return "图片过大（\(size(bytes))）· \(name)"
    }

    /// VoiceOver: "图片：截图说明" or "图片".
    public static func label(alt: String) -> String {
        let alt = alt.trimmingCharacters(in: .whitespacesAndNewlines)
        return alt.isEmpty || alt.lowercased() == "image" ? "图片" : "图片：\(alt)"
    }

    /// "12.3 MB", "850 KB".
    public static func size(_ bytes: Int) -> String {
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", Double(bytes) / 1024 / 1024) }
        return "\(max(1, Int((Double(bytes) / 1024).rounded()))) KB"
    }
}
