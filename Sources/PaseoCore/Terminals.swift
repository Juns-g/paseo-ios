import Foundation

/// A daemon terminal (a PTY the daemon keeps running) in a workspace.
public struct TerminalInfo: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The title the shell set (OSC 0/2), when any.
    public var title: String?
    public var cwd: String?

    public init(id: String, name: String, title: String? = nil, cwd: String? = nil) {
        self.id = id
        self.name = name
        self.title = title
        self.cwd = cwd
    }

    public var displayTitle: String {
        if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty { return title }
        return name.isEmpty ? "终端" : name
    }
}

/// What the daemon's terminal stream delivers, in order.
public enum TerminalChunk: Equatable, Sendable {
    /// Live output bytes, fed to the emulator as they are.
    case output(Data)
    /// The terminal's current screen (and some scrollback): reset the emulator, then feed it.
    case restore(Data)
    /// The stream ended: nil when the process exited, else why observing it failed.
    case exit(String?)

    init(kind: String, data: Data) {
        switch kind {
        case "restore": self = .restore(data)
        case "exit": self = .exit(data.isEmpty ? nil : String(decoding: data, as: UTF8.self))
        default: self = .output(data)
        }
    }
}

/// Collects terminal chunks on the JavaScript queue and hands them to the main thread in batches:
/// one main-queue hop per burst instead of one per WebSocket frame. Adjacent output is merged, and
/// a restore drops whatever that terminal had pending before it (the restore redraws everything).
public final class TerminalStreamBatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [(id: String, chunks: [TerminalChunk])] = []
    private var scheduled = false

    public init() {}

    /// Adds a chunk; returns true when the caller must schedule a `drain()` (none is scheduled yet).
    public func append(_ chunk: TerminalChunk, for id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let index = pending.firstIndex(where: { $0.id == id }) {
            switch chunk {
            case .restore:
                pending[index].chunks = [chunk]
            case .output(let data):
                if case .output(let previous)? = pending[index].chunks.last {
                    pending[index].chunks[pending[index].chunks.count - 1] = .output(previous + data)
                } else {
                    pending[index].chunks.append(chunk)
                }
            case .exit:
                pending[index].chunks.append(chunk)
            }
        } else {
            pending.append((id, [chunk]))
        }
        if scheduled { return false }
        scheduled = true
        return true
    }

    /// Everything pending, by terminal in first-arrival order.
    public func drain() -> [(id: String, chunks: [TerminalChunk])] {
        lock.lock()
        defer { lock.unlock() }
        let batch = pending
        pending = []
        scheduled = false
        return batch
    }
}

// MARK: - Keys

/// The terminal accessory row's keys and the bytes each one sends.
public enum TerminalKey: String, CaseIterable, Sendable {
    case escape, tab, up, down, left, right, pipe, tilde, slash, dash

    /// Arrow keys follow DECCKM: `ESC O A` in application cursor mode (vim, less), `ESC [ A` otherwise.
    public func bytes(applicationCursor: Bool) -> [UInt8] {
        let arrow: (UInt8) -> [UInt8] = { [0x1B, applicationCursor ? 0x4F : 0x5B, $0] }
        switch self {
        case .escape: return [0x1B]
        case .tab: return [0x09]
        case .up: return arrow(0x41)
        case .down: return arrow(0x42)
        case .right: return arrow(0x43)
        case .left: return arrow(0x44)
        case .pipe: return Array("|".utf8)
        case .tilde: return Array("~".utf8)
        case .slash: return Array("/".utf8)
        case .dash: return Array("-".utf8)
        }
    }

    public var label: String {
        switch self {
        case .escape: return "Esc"
        case .tab: return "Tab"
        case .up: return "↑"
        case .down: return "↓"
        case .left: return "←"
        case .right: return "→"
        case .pipe: return "|"
        case .tilde: return "~"
        case .slash: return "/"
        case .dash: return "-"
        }
    }

    /// Arrow keys repeat while held.
    public var repeats: Bool { [.up, .down, .left, .right].contains(self) }

    /// The byte Ctrl turns a typed character into: `a`…`z` (either case) and `@[\]^_` map to
    /// 0x00…0x1F, space to NUL, `?` to DEL. Nil for anything else (sent unchanged). Used when an input
    /// method (Pinyin) would otherwise start composing the letter typed after the accessory's Ctrl.
    public static func control(_ text: String) -> UInt8? {
        guard text.count == 1, let ascii = text.first?.asciiValue else { return nil }
        switch ascii {
        case 0x61...0x7A: return ascii - 0x60
        case 0x40...0x5F: return ascii - 0x40
        case 0x20: return 0x00
        case 0x3F: return 0x7F
        default: return nil
        }
    }
}

/// Follows DECCKM (`CSI ? 1 h` / `CSI ? 1 l`, also inside a parameter list such as `CSI ? 1 ; 1049 h`)
/// and full resets (`ESC c`) in the output stream, across chunk boundaries, so accessory arrow keys
/// send what the running program expects.
public struct CursorKeyModeTracker: Sendable {
    public private(set) var applicationCursor = false
    private enum State: Sendable { case ground, escape, csi }
    private var state = State.ground
    private var parameters: [UInt8] = []

    public init() {}

    public mutating func reset() {
        applicationCursor = false
        state = .ground
        parameters = []
    }

    public mutating func consume(_ bytes: some Sequence<UInt8>) {
        for byte in bytes {
            switch state {
            case .ground:
                if byte == 0x1B { state = .escape }
            case .escape:
                switch byte {
                case 0x5B: state = .csi; parameters = []
                case 0x63: reset()                              // ESC c (RIS)
                case 0x1B: state = .escape
                default: state = .ground
                }
            case .csi:
                switch byte {
                case 0x30...0x3F:
                    if parameters.count < 64 { parameters.append(byte) }
                case 0x20...0x2F:
                    break
                case 0x40...0x7E:
                    finish(final: byte)
                    state = .ground
                case 0x1B:
                    state = .escape
                default:
                    state = .ground
                }
            }
        }
    }

    private mutating func finish(final: UInt8) {
        guard final == 0x68 || final == 0x6C, parameters.first == 0x3F else { return }   // h / l, private
        let list = String(decoding: parameters.dropFirst(), as: UTF8.self).split(separator: ";")
        if list.contains("1") { applicationCursor = final == 0x68 }
    }
}
