import Foundation

/// Backs the JS `WebSocket` polyfill with `URLSessionWebSocketTask`.
/// Delegate callbacks and receive completions run on the JS queue, so events can
/// go straight into JavaScript. Each socket reports exactly one `.close`.
final class WebSocketHost: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    enum Event {
        case open(protocolName: String)
        case text(String)
        case binary(Data)
        case error(String)
        case close(code: Int, reason: String)
    }

    /// Matches the daemon's MAX_WEBSOCKET_MESSAGE_BYTES; the URLSession default is 1 MiB.
    private static let maximumMessageSize = 100 * 1024 * 1024

    private let queue: DispatchQueue
    private let emit: (Int, Event) -> Void
    private var session: URLSession!
    private var tasks: [Int: URLSessionWebSocketTask] = [:]

    init(queue: DispatchQueue, emit: @escaping (Int, Event) -> Void) {
        self.queue = queue
        self.emit = emit
        super.init()
        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }

    func open(id: Int, url: String, protocols: [String]) {
        guard let url = URL(string: url) else {
            queue.async { self.finish(id: id, code: 1006, reason: "Invalid URL", error: "Invalid URL") }
            return
        }
        // An empty list would still send an empty Sec-WebSocket-Protocol header, which servers reject.
        let task = protocols.isEmpty ? session.webSocketTask(with: url) : session.webSocketTask(with: url, protocols: protocols)
        task.maximumMessageSize = Self.maximumMessageSize
        task.taskDescription = String(id)
        tasks[id] = task
        task.resume()
    }

    func send(id: Int, message: URLSessionWebSocketTask.Message) {
        tasks[id]?.send(message) { [weak self] error in
            if let error { self?.finish(id: id, code: 1006, reason: error.localizedDescription, error: error.localizedDescription) }
        }
    }

    func close(id: Int, code: Int, reason: String) {
        guard let task = tasks[id] else { return }
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason.data(using: .utf8))
        // A locally initiated close does not reliably produce a delegate callback.
        queue.async { self.finish(id: id, code: code, reason: reason, error: nil) }
    }

    func closeAll() {
        for (id, task) in tasks {
            task.cancel(with: .goingAway, reason: nil)
            tasks[id] = nil
        }
        session.invalidateAndCancel()
    }

    private func receive(id: Int, task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, self.tasks[id] === task else { return }
            switch result {
            case .success(.string(let text)):
                self.emit(id, .text(text))
            case .success(.data(let data)):
                self.emit(id, .binary(data))
            case .success:
                break
            case .failure(let error):
                let code = task.closeCode == .invalid ? 1006 : task.closeCode.rawValue
                let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) } ?? error.localizedDescription
                self.finish(id: id, code: code, reason: reason, error: code == 1006 ? error.localizedDescription : nil)
                return
            }
            self.receive(id: id, task: task)
        }
    }

    private func finish(id: Int, code: Int, reason: String, error: String?) {
        guard tasks.removeValue(forKey: id) != nil else { return }
        if let error { emit(id, .error(error)) }
        emit(id, .close(code: code, reason: reason))
    }

    private func id(of task: URLSessionTask) -> Int? {
        task.taskDescription.flatMap(Int.init)
    }

    // MARK: URLSessionWebSocketDelegate

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocolName: String?) {
        guard let id = id(of: webSocketTask), tasks[id] === webSocketTask else { return }
        emit(id, .open(protocolName: protocolName ?? ""))
        receive(id: id, task: webSocketTask)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard let id = id(of: webSocketTask) else { return }
        finish(id: id, code: closeCode.rawValue, reason: reason.flatMap { String(data: $0, encoding: .utf8) } ?? "", error: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = id(of: task) else { return }
        var message = error?.localizedDescription ?? ""
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            message = "WebSocket 握手失败（HTTP \(http.statusCode)）"
        }
        finish(id: id, code: 1006, reason: message, error: error == nil ? nil : message)
    }
}
