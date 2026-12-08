import Foundation

/// One terminal this device is watching: its stream state, and the way keystrokes and size go back.
/// The view feeds `onChunk` into its emulator; the session re-attaches it after reconnects.
@Observable @MainActor
public final class TerminalConnection {
    public enum State: Equatable, Sendable {
        case attaching
        case live
        /// The connection dropped; it re-attaches (with a restore) when the host is back.
        case reconnecting
        /// The process ended (nil) or the daemon stopped the stream (its reason).
        case ended(String?)
        case failed(String)
    }

    public let terminal: TerminalInfo
    public private(set) var state: State = .attaching
    /// The size this device last showed it at (rows, cols); claimed when attaching.
    @ObservationIgnored public private(set) var size: (rows: Int, cols: Int)?
    /// Chunks in stream order, on the main thread. Chunks that arrive before a view is attached
    /// are kept (up to a restore) and replayed when one is set.
    @ObservationIgnored public var onChunk: ((TerminalChunk) -> Void)? {
        didSet {
            guard let onChunk, !backlog.isEmpty else { return }
            let replay = backlog
            backlog = []
            replay.forEach(onChunk)
        }
    }

    @ObservationIgnored private weak var session: HostSession?
    @ObservationIgnored private var backlog: [TerminalChunk] = []
    @ObservationIgnored private var started = false

    init(terminal: TerminalInfo, session: HostSession) {
        self.terminal = terminal
        self.session = session
    }

    public var id: String { terminal.id }

    /// Starts watching (once); later attaches come from the session on reconnect.
    public func start(rows: Int?, cols: Int?) {
        if let rows, let cols, rows > 0, cols > 0 { size = (rows, cols) }
        guard !started, let session else { return }
        started = true
        Task { await session.attach(self) }
    }

    /// Stops watching. The terminal keeps running on the host.
    public func detach() {
        onChunk = nil
        backlog = []
        session?.detach(self)
    }

    public func send(_ text: String) {
        guard state == .live || state == .attaching, !text.isEmpty else { return }
        session?.terminalInput(terminal.id, text)
    }

    public func send(_ bytes: [UInt8]) {
        send(String(decoding: bytes, as: UTF8.self))
    }

    public func resize(rows: Int, cols: Int) {
        guard rows > 0, cols > 0 else { return }
        if let size, size.rows == rows, size.cols == cols { return }
        size = (rows, cols)
        session?.terminalResize(terminal.id, rows: rows, cols: cols)
    }

    /// Tries again after a failure or once the host is back.
    public func retry() {
        guard let session else { return }
        Task { await session.attach(self) }
    }

    // MARK: - From the session

    func attaching() {
        if case .ended = state { return }
        if state != .live { state = .attaching }
    }

    func attached() {
        if state == .attaching || state == .reconnecting { state = .live }
    }

    func connectionLost() {
        switch state {
        case .ended, .failed: break
        default: state = .reconnecting
        }
    }

    func failed(_ message: String) {
        state = .failed(message)
    }

    func receive(_ chunks: [TerminalChunk]) {
        for chunk in chunks {
            switch chunk {
            case .restore:
                if state != .live { state = .live }
            case .exit(let reason):
                state = .ended(reason)
                session?.terminalEnded(self)
            case .output:
                break
            }
            if let onChunk {
                onChunk(chunk)
            } else if case .restore = chunk {
                backlog = [chunk]
            } else {
                backlog.append(chunk)
            }
        }
    }
}
