import Foundation

/// One entry of a host directory listing (the daemon's read-only file explorer).
public struct FileEntry: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case file, directory }

    public var name: String
    /// Relative to the workspace directory the listing was asked for.
    public var path: String
    public var kind: Kind
    public var size: Int?
    /// Milliseconds since 1970.
    public var modifiedAt: Double?

    public init(name: String, path: String, kind: Kind, size: Int? = nil, modifiedAt: Double? = nil) {
        self.name = name
        self.path = path
        self.kind = kind
        self.size = size
        self.modifiedAt = modifiedAt
    }

    public var id: String { path }
    public var isDirectory: Bool { kind == .directory }
    public var modified: Date? { modifiedAt.map { Date(timeIntervalSince1970: $0 / 1000) } }

    /// Directories first, then names in Finder order (numbers compared as numbers, case-insensitive).
    public static func sorted(_ entries: [FileEntry]) -> [FileEntry] {
        entries.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.path < b.path : order == .orderedAscending
        }
    }
}

public struct DirectoryListing: Codable, Sendable {
    public var path: String
    public var entries: [FileEntry]
}

/// A whole file read through the daemon (capped).
public struct FileContent: Sendable {
    /// The daemon's classification: "text", "image" or "binary".
    public var kind: String
    public var mime: String
    public var data: Data
}

/// A one-time download of a host file.
public struct FileDownload: Codable, Sendable {
    public var fileName: String?
    public var mimeType: String?
    public var size: Int?
    /// The daemon's HTTP download URL, only on a direct route; relay hosts read over the socket.
    public var url: String?
}

// MARK: - Paths

/// Host paths as the app shows them: the home directory as `~` (`/Users/me/code/x` → `~/code/x`,
/// `/home/me/x` → `~/x`). Long ones are cut in the middle by the view (`.truncationMode(.middle)`).
public enum PathDisplay {
    public static func abbreviated(_ path: String) -> String {
        for prefix in ["/Users/", "/home/"] where path.hasPrefix(prefix) {
            let rest = path.dropFirst(prefix.count)
            guard let user = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first, !user.isEmpty else { continue }
            let tail = rest.dropFirst(user.count)
            return tail.isEmpty || tail == "/" ? "~" : "~" + tail
        }
        if path == "/root" || path.hasPrefix("/root/") { return "~" + path.dropFirst("/root".count) }
        return path
    }
}

/// Workspace-relative paths as the file browser uses them: "." is the workspace root.
public enum FilePath {
    public static let root = "."

    /// Trims slashes and "./" so every spelling of a folder is one key.
    public static func normalized(_ path: String) -> String {
        let isAbsolute = path.hasPrefix("/")
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) where part != "." {
            if part == "..", let last = parts.last, last != ".." { parts.removeLast() } else { parts.append(part) }
        }
        if isAbsolute { return "/" + parts.joined(separator: "/") }
        return parts.isEmpty ? root : parts.joined(separator: "/")
    }

    public static func join(_ directory: String, _ name: String) -> String {
        normalized(normalized(directory) == root ? name : "\(directory)/\(name)")
    }

    public static func parent(of path: String) -> String? {
        let path = normalized(path)
        guard path != root, path != "/" else { return nil }
        guard let slash = path.lastIndex(of: "/") else { return root }
        if slash == path.startIndex { return "/" }
        return String(path[..<slash])
    }

    public static func name(of path: String) -> String {
        let path = normalized(path)
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    /// A folder's place in its workspace, as its title's subtitle: "example-workspace/docs/current". Deep
    /// folders keep the workspace and the last two folders ("example-workspace/…/current/2026"), so the line
    /// stays short and both ends stay readable.
    public static func trail(_ path: String, workspace: String, maxParts: Int = 4) -> String {
        let path = normalized(path)
        let parts = [workspace] + (path == root ? [] : path.split(separator: "/").map(String.init))
        guard parts.count > maxParts, maxParts >= 3 else { return parts.joined(separator: "/") }
        return ([parts[0], "…"] + parts.suffix(maxParts - 2)).joined(separator: "/")
    }

    /// The absolute path on the host, for display and copying.
    public static func absolute(_ path: String, in workspace: String) -> String {
        let path = normalized(path)
        if path.hasPrefix("/") { return path }
        let base = workspace.hasSuffix("/") && workspace.count > 1 ? String(workspace.dropLast()) : workspace
        return path == root ? base : "\(base == "/" ? "" : base)/\(path)"
    }
}

/// The breadcrumb above a folder: the workspace root, then each folder down to this one.
public struct Breadcrumb: Hashable, Sendable {
    public var title: String
    public var path: String

    public static func trail(for path: String, rootTitle: String) -> [Breadcrumb] {
        let path = FilePath.normalized(path)
        var trail = [Breadcrumb(title: rootTitle, path: FilePath.root)]
        guard path != FilePath.root else { return trail }
        var current = ""
        for part in path.split(separator: "/") {
            current = current.isEmpty ? String(part) : "\(current)/\(part)"
            trail.append(Breadcrumb(title: String(part), path: current))
        }
        return trail
    }
}

// MARK: - Preview

public enum FilePreviewKind: Equatable, Sendable {
    case text, image, other

    /// Text and code show inline; up to this much is read.
    public static let textLimit = 1 * 1024 * 1024
    /// Images decode inline up to this size.
    public static let imageLimit = 20 * 1024 * 1024
    /// Sharing / Quick Look through the socket (relay routes); direct routes download over HTTP.
    public static let socketDownloadLimit = 32 * 1024 * 1024

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "ico"]
    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "rst", "log", "csv", "tsv", "json", "jsonl", "yaml", "yml", "toml", "ini", "cfg", "conf",
        "xml", "html", "htm", "css", "scss", "less", "js", "mjs", "cjs", "jsx", "ts", "tsx", "swift", "m", "mm", "h", "hpp",
        "c", "cc", "cpp", "cs", "java", "kt", "kts", "go", "rs", "py", "rb", "php", "pl", "lua", "sh", "bash", "zsh", "fish",
        "ps1", "sql", "graphql", "proto", "gradle", "vue", "svelte", "astro", "dart", "scala", "clj", "ex", "exs", "erl",
        "hs", "ml", "r", "jl", "zig", "nim", "tf", "dockerfile", "makefile", "cmake", "lock", "env", "gitignore", "editorconfig",
        "svg", "plist", "entitlements", "pbxproj", "xcconfig", "strings", "patch", "diff",
    ]
    private static let textNames: Set<String> = [
        "makefile", "dockerfile", "license", "licence", "readme", "changelog", "authors", "notice", "gemfile", "podfile",
        "procfile", "brewfile", "justfile", ".gitignore", ".gitattributes", ".editorconfig", ".npmrc", ".env", ".prettierrc",
    ]

    /// By file name: known text and code, images; everything else goes to Quick Look / share.
    public static func classify(_ name: String) -> FilePreviewKind {
        let lower = name.lowercased()
        if textNames.contains(lower) { return .text }
        guard let dot = lower.lastIndex(of: "."), dot != lower.startIndex || lower.count > 1 else { return .other }
        let ext = String(lower[lower.index(after: dot)...])
        if imageExtensions.contains(ext) { return .image }
        if textExtensions.contains(ext) { return .text }
        return .other
    }
}

/// File dates in the system's own language. The app has no localisations, so `Locale.current`
/// formats in English ("Dec 9, 2026 at 3:17"); the user's first preferred language is used instead.
public enum FileDate {
    public static var preferredLocale: Locale {
        var locale = Locale(identifier: Locale.preferredLanguages.first ?? "zh-Hans")
        if locale.region == nil, let region = Locale.current.region {
            locale = Locale(identifier: "\(locale.identifier)_\(region.identifier)")
        }
        return locale
    }

    public static func format(_ date: Date, locale: Locale = preferredLocale, timeZone: TimeZone = .current) -> String {
        // The locale's own field order and words, with a two-digit hour ("2026年12月9日 03:17"); its
        // standard short time leaves the hour unpadded ("3:17").
        var style = Date.FormatStyle(locale: locale).year().month(.abbreviated).day()
            .hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits)
        style.timeZone = timeZone
        return date.formatted(style)
    }
}

/// "1.2 MB" style sizes for the file list (decimal units, as Finder and Files show them).
public enum ByteCount {
    public static func format(_ bytes: Int) -> String {
        if bytes < 1000 { return "\(bytes) B" }
        let units = ["KB", "MB", "GB", "TB"]
        var value = Double(bytes) / 1000
        var unit = 0
        while value >= 999.95 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let text = value < 10 ? String(format: "%.1f", value) : String(format: "%.0f", value)
        return "\(text) \(units[unit])"
    }
}
