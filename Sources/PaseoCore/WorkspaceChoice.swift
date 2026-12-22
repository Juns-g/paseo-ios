// Adapted from monocode-native/crates/monocode-gpui/paseo-prototype/host-adapter.mjs (`workspaceChoices`,
// `create`) and worktrees.mjs (`validateWorktreeSpec`), MIT, Copyright (c) 2026 Nick and contributors;
// checkout and diff shapes follow paseo/packages/protocol (Apache-2.0, Copyright (c) 2025-present
// Mohamed Boudra).
import Foundation

/// Where a new conversation starts, besides the project directory (`nil` in `LaunchRequest`).
/// At most one of: an existing workspace, an existing worktree, or a new worktree.
public enum WorkspaceChoice: Codable, Hashable, Sendable {
    /// A daemon-managed directory with no project.
    case standalone
    /// Another agent in a live workspace of the same project.
    case workspace(id: String)
    /// A new workspace on a Paseo worktree that already exists.
    case existingWorktree(path: String)
    /// A worktree cut when the message is sent; both names are optional (the daemon picks).
    case newWorktree(branchName: String?, baseBranch: String?)

    private enum Key: String, CodingKey { case kind, workspaceId, path, branchName, baseBranch }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .standalone:
            try c.encode("standalone", forKey: .kind)
        case .workspace(let id):
            try c.encode("workspace", forKey: .kind)
            try c.encode(id, forKey: .workspaceId)
        case .existingWorktree(let path):
            try c.encode("existingWorktree", forKey: .kind)
            try c.encode(path, forKey: .path)
        case .newWorktree(let branch, let base):
            try c.encode("newWorktree", forKey: .kind)
            try c.encodeIfPresent(branch, forKey: .branchName)
            try c.encodeIfPresent(base, forKey: .baseBranch)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "standalone": self = .standalone
        case "workspace": self = .workspace(id: try c.decode(String.self, forKey: .workspaceId))
        case "existingWorktree": self = .existingWorktree(path: try c.decode(String.self, forKey: .path))
        case "newWorktree":
            self = .newWorktree(branchName: try c.decodeIfPresent(String.self, forKey: .branchName),
                                baseBranch: try c.decodeIfPresent(String.self, forKey: .baseBranch))
        case let kind:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown kind \(kind)")
        }
    }
}

/// A live workspace of a project (`workspaceChoices`: not archived, not internal, newest first, ≤ 20).
public struct WorkspaceOption: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var cwd: String
    /// "directory", "worktree", "checkout" or "local_checkout".
    public var kind: String
    public var branch: String?
    public var activityAt: Double?

    public init(id: String, title: String, cwd: String, kind: String, branch: String? = nil, activityAt: Double? = nil) {
        self.id = id; self.title = title; self.cwd = cwd; self.kind = kind; self.branch = branch; self.activityAt = activityAt
    }
}

public struct WorktreeInfo: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var branchName: String?
    public var createdAt: Double?
    public var id: String { path }
}

/// A project's checkout, its Paseo worktrees and up to 30 branches to cut a new one from.
public struct WorktreeOptions: Codable, Hashable, Sendable {
    public var isGit: Bool
    public var currentBranch: String?
    public var baseRef: String?
    public var worktrees: [WorktreeInfo]
    public var branches: [String]

    public init(isGit: Bool, currentBranch: String? = nil, baseRef: String? = nil, worktrees: [WorktreeInfo] = [], branches: [String] = []) {
        self.isGit = isGit; self.currentBranch = currentBranch; self.baseRef = baseRef
        self.worktrees = worktrees; self.branches = branches
    }
}

/// Monocode's `validateWorktreeSpec` branch rule (git's ref-format essentials).
public enum WorktreeSpec {
    /// nil when valid (empty means "let the daemon pick"), otherwise the message to show.
    public static func problem(branchName: String?, baseBranch: String?) -> String? {
        if let name = trimmed(branchName), !isValidBranch(name) { return "分支名称格式无效，请检查后重试。" }
        if let base = trimmed(baseBranch), !isValidBranch(base) { return "基线分支名称格式无效，请检查后重试。" }
        return nil
    }

    /// The choice to send, with blank names dropped.
    public static func choice(branchName: String?, baseBranch: String?) -> WorkspaceChoice {
        .newWorktree(branchName: trimmed(branchName), baseBranch: trimmed(baseBranch))
    }

    public static func isValidBranch(_ name: String) -> Bool {
        guard (1...128).contains(name.count), !name.hasPrefix("/"), !name.hasPrefix("-"),
              !name.hasSuffix("/"), !name.hasSuffix("."), !name.hasSuffix(".lock"),
              !name.contains(".."), !name.contains("//"), !name.contains("@{") else { return false }
        let banned = CharacterSet(charactersIn: "~^:?*[\\").union(.whitespacesAndNewlines)
        return name.unicodeScalars.allSatisfy { !banned.contains($0) }
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// One idempotency key per user send: the same inputs (a double tap, or 重试 after a failure) reuse
/// it, so the daemon never makes a second workspace, worktree or agent; changed inputs get a new one.
/// A send whose acknowledgement didn't match (`isNoReplay`) is blocked: the same inputs can't be sent
/// again until the user refreshes or changes them, as Monocode's "do not replay".
public struct SendIdentity<Input: Hashable & Sendable>: Sendable {
    private var input: Input?
    private var current: String?
    private var blocked = false

    public init() {}

    /// The bridge's errors for an acknowledgement that must not be replayed end with this.
    public static var noReplayMarker: String { "不要重试" }

    public static func isNoReplay(_ error: Error) -> Bool {
        error.localizedDescription.contains(noReplayMarker)
    }

    public mutating func key(for input: Input, make: () -> String = { UUID().uuidString }) -> String {
        if let current, self.input == input { return current }
        let fresh = make()
        self.input = input
        current = fresh
        blocked = false
        return fresh
    }

    /// The key already given for these inputs, if any (a retry), without making one.
    public func existingKey(for input: Input) -> String? {
        self.input == input ? current : nil
    }

    /// The daemon's acknowledgement for this send didn't match: never reissue it.
    public mutating func block() { blocked = true }

    /// Whether sending these inputs again is refused (only the blocked send's own inputs are).
    public func isBlocked(for input: Input) -> Bool { blocked && self.input == input }

    /// After a send succeeded, or when the user edits the inputs.
    public mutating func reset() {
        input = nil
        current = nil
        blocked = false
    }
}

/// An image to send with a message (`SendMessageOptions.images`): base64 data and its MIME type.
public struct OutgoingImage: Codable, Hashable, Sendable {
    public var data: String
    public var mimeType: String
    public init(data: String, mimeType: String) { self.data = data; self.mimeType = mimeType }
}

// MARK: - Changes (read only)

public struct CheckoutStatus: Codable, Hashable, Sendable {
    public var isGit: Bool
    public var currentBranch: String?
    public var baseRef: String?
    public var isDirty: Bool?
    public var ahead: Int?
    public var behind: Int?
    public var error: String?
}

public enum DiffMode: String, Codable, Sendable, CaseIterable {
    case uncommitted, base
}

public struct DiffLine: Codable, Hashable, Sendable {
    /// "context", "add", "remove" or "header".
    public var type: String
    public var content: String
}

public struct DiffHunk: Codable, Hashable, Sendable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    public var lines: [DiffLine]
}

public struct DiffFile: Codable, Hashable, Sendable, Identifiable {
    public var path: String
    public var oldPath: String?
    public var isNew: Bool
    public var isDeleted: Bool
    public var additions: Int
    public var deletions: Int
    /// "ok", "binary" or "too_large".
    public var status: String
    public var hunks: [DiffHunk]
    public var id: String { path }
}

public struct CheckoutDiff: Codable, Hashable, Sendable {
    public var files: [DiffFile]
}
