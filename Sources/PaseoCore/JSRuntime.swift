import CryptoKit
import Foundation
import JavaScriptCore
import Security

/// A JavaScriptCore context confined to one serial queue, plus the host APIs the
/// bundled Paseo SDK needs (`__native`, consumed by `js/src/polyfills.ts`).
///
/// Every member is touched only on `queue`; that confinement is what makes the
/// `@unchecked Sendable` sound.
final class JSRuntime: @unchecked Sendable {
    let queue = DispatchQueue(label: AppIdentity.scoped("js"), qos: .userInitiated)

    /// Called on `queue` with each event JSON posted by the bundle.
    var onPost: ((String) -> Void)?
    /// Called on `queue` with each reply: request id, error message, value JSON.
    var onReply: ((Int, String?, String) -> Void)?
    var onLog: ((String, String) -> Void)?
    /// Called on `queue` with terminal stream bytes: terminal id, kind ("output", "restore", "exit"), bytes.
    var onTerminal: ((String, String, Data) -> Void)?

    var deviceKey: () throws -> Curve25519.Signing.PrivateKey = {
        try DeviceIdentity.key()
    }
    var devicePin: (String, String) -> String = { scope, update in
        let key = AppIdentity.scoped("device-pin.") + scope
        if !update.isEmpty { UserDefaults.standard.set(update, forKey: key) }
        return UserDefaults.standard.string(forKey: key) ?? "null"
    }
    private var context: JSContext?
    private var timers: [Int: DispatchWorkItem] = [:]
    private var sockets: WebSocketHost?

    /// Creates the context and evaluates `script`. Must be called on `queue`.
    func load(script: String) throws {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let context = JSContext() else { throw BridgeError.runtime("无法创建 JSContext") }
        context.name = "Paseo"
        self.context = context
        sockets = WebSocketHost(queue: queue) { [weak self] id, event in
            self?.deliver(socket: id, event: event)
        }
        context.setObject(makeNativeHost(context), forKeyedSubscript: "__native" as NSString)
        context.evaluateScript(script, withSourceURL: URL(string: "paseo-bridge.js"))
        if let exception = context.exception {
            throw BridgeError.runtime("bundle: \(exception)")
        }
        // Later exceptions surface inside callbacks; log them instead of dropping them.
        context.exceptionHandler = { [weak self] _, exception in
            let stack = exception?.objectForKeyedSubscript("stack")?.toString() ?? ""
            self?.onLog?("error", "JS exception: \(exception?.toString() ?? "unknown")\n\(stack)")
        }
    }

    /// Invokes `object.method(...)`, or a global function when `object` is nil. Must be called on `queue`.
    func call(_ method: String, on object: String? = nil, _ arguments: [Any]) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard let context else { return }
        let target = object.map { context.objectForKeyedSubscript($0) } ?? context.globalObject
        target?.invokeMethod(method, withArguments: arguments)
    }

    /// Releases sockets, timers and the context. Must be called on `queue`.
    func shutdown() {
        dispatchPrecondition(condition: .onQueue(queue))
        timers.values.forEach { $0.cancel() }
        timers.removeAll()
        sockets?.closeAll()
        sockets = nil
        context = nil
    }

    // MARK: - Host APIs

    private func makeNativeHost(_ context: JSContext) -> JSValue {
        let host = JSValue(newObjectIn: context)!
        func define(_ name: String, _ block: Any) {
            host.setObject(block, forKeyedSubscript: name as NSString)
        }
        let post: @convention(block) (String) -> Void = { [weak self] json in self?.onPost?(json) }
        let reply: @convention(block) (Int, JSValue, String) -> Void = { [weak self] id, error, json in
            self?.onReply?(id, error.isString ? error.toString() : nil, json)
        }
        let log: @convention(block) (String, String) -> Void = { [weak self] level, message in
            self?.onLog?(level, message)
        }
        let timer: @convention(block) (Int, Double) -> Void = { [weak self] id, ms in self?.schedule(timer: id, ms: ms) }
        let cancelTimer: @convention(block) (Int) -> Void = { [weak self] id in self?.timers.removeValue(forKey: id)?.cancel() }
        let wsOpen: @convention(block) (Int, String, [String]) -> Void = { [weak self] id, url, protocols in
            self?.sockets?.open(id: id, url: url, protocols: protocols)
        }
        let wsSend: @convention(block) (Int, JSValue) -> Void = { [weak self] id, data in
            if data.isString {
                self?.sockets?.send(id: id, message: .string(data.toString()))
            } else if let bytes = JSBytes(data) {
                self?.sockets?.send(id: id, message: .data(bytes.data()))
            }
        }
        let wsClose: @convention(block) (Int, Int, String) -> Void = { [weak self] id, code, reason in
            self?.sockets?.close(id: id, code: code, reason: reason)
        }
        let randomFill: @convention(block) (JSValue) -> Void = { array in
            guard let bytes = JSBytes(array), bytes.count > 0 else { return }
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.pointer)
        }
        let utf8Encode: @convention(block) (String) -> JSValue = { text in
            JSValue.uint8Array(Data(text.utf8), in: JSContext.current())
        }
        let utf8Decode: @convention(block) (JSValue) -> String = { value in
            guard let bytes = JSBytes(value) else { return "" }
            return String(decoding: UnsafeRawBufferPointer(start: bytes.pointer, count: bytes.count), as: UTF8.self)
        }
        let publicKey: @convention(block) () -> String = { [weak self] in
            do { return try self?.deviceKey().publicKey.rawRepresentation.base64EncodedString() ?? "" }
            catch {
                JSContext.current()?.exception = JSValue(newErrorFromMessage: error.localizedDescription, in: JSContext.current())
                return ""
            }
        }
        let sign: @convention(block) (JSValue) -> String = { [weak self] transcript in
            guard let self, let bytes = JSBytes(transcript), bytes.count <= 4096,
                  let signature = try? deviceKey().signature(for: bytes.data()) else { return "" }
            return signature.base64EncodedString()
        }
        let pin: @convention(block) (String, String) -> String = { [weak self] scope, update in
            self?.devicePin(scope, update) ?? "null"
        }
        let digest: @convention(block) (String) -> String = { invite in
            Data(SHA256.hash(data: Data(invite.utf8))).base64EncodedString()
        }
        define("devicePublicKey", publicKey)
        define("signDeviceChallenge", sign)
        define("devicePin", pin)
        define("inviteDigest", digest)
        define("post", post)
        define("reply", reply)
        define("log", log)
        define("timer", timer)
        define("cancelTimer", cancelTimer)
        define("wsOpen", wsOpen)
        define("wsSend", wsSend)
        define("wsClose", wsClose)
        define("randomFill", randomFill)
        define("utf8Encode", utf8Encode)
        define("utf8Decode", utf8Decode)
        // Image bytes on their way to Swift: one copy, no per-character JS loop.
        let base64: @convention(block) (JSValue) -> String = { value in
            JSBytes(value)?.data().base64EncodedString() ?? ""
        }
        define("base64", base64)
        // Terminal output: one copy of the bytes, no JSON or base64, off the event channel.
        let term: @convention(block) (String, String, JSValue) -> Void = { [weak self] id, kind, value in
            self?.onTerminal?(id, kind, JSBytes(value)?.data() ?? Data())
        }
        define("term", term)
        return host
    }

    private func schedule(timer id: Int, ms: Double) {
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.timers.removeValue(forKey: id) != nil else { return }
            self.call("__paseoTimer", [id])
        }
        timers[id] = item
        queue.asyncAfter(deadline: .now() + .milliseconds(Int(ms)), execute: item)
    }

    private func deliver(socket id: Int, event: WebSocketHost.Event) {
        guard let context else { return }
        switch event {
        case .open(let protocolName):
            call("__paseoWs", [id, "open", protocolName])
        case .text(let text):
            call("__paseoWs", [id, "message", text])
        case .binary(let data):
            call("__paseoWs", [id, "message", JSValue.arrayBuffer(data, in: context)])
        case .error(let message):
            call("__paseoWs", [id, "error", message])
        case .close(let code, let reason):
            call("__paseoWs", [id, "close", NSNull(), code, reason])
        }
    }
}

/// A temporary view of an ArrayBuffer or typed array's bytes, valid during the host call.
private struct JSBytes {
    let pointer: UnsafeMutableRawPointer
    let count: Int

    init?(_ value: JSValue) {
        guard let ctx = value.context?.jsGlobalContextRef, let ref = value.jsValueRef else { return nil }
        let type = JSValueGetTypedArrayType(ctx, ref, nil)
        let object = JSValueToObject(ctx, ref, nil)
        switch type {
        case kJSTypedArrayTypeNone:
            return nil
        case kJSTypedArrayTypeArrayBuffer:
            guard let base = JSObjectGetArrayBufferBytesPtr(ctx, object, nil) else { return nil }
            pointer = base
            count = JSObjectGetArrayBufferByteLength(ctx, object, nil)
        default:
            // The bytes pointer is the start of the backing buffer, not of the view.
            guard let base = JSObjectGetTypedArrayBytesPtr(ctx, object, nil) else { return nil }
            pointer = base + JSObjectGetTypedArrayByteOffset(ctx, object, nil)
            count = JSObjectGetTypedArrayByteLength(ctx, object, nil)
        }
    }

    func data() -> Data { Data(bytes: pointer, count: count) }
}

private extension JSValue {
    static func arrayBuffer(_ data: Data, in context: JSContext) -> JSValue {
        let ctx = context.jsGlobalContextRef
        let bytes = copyToMalloc(data)
        let object = JSObjectMakeArrayBufferWithBytesNoCopy(ctx, bytes, data.count, { bytes, _ in free(bytes) }, nil, nil)
        return JSValue(jsValueRef: object, in: context)
    }

    static func uint8Array(_ data: Data, in context: JSContext) -> JSValue {
        let ctx = context.jsGlobalContextRef
        let bytes = copyToMalloc(data)
        let object = JSObjectMakeTypedArrayWithBytesNoCopy(
            ctx, kJSTypedArrayTypeUint8Array, bytes, data.count, { bytes, _ in free(bytes) }, nil, nil)
        return JSValue(jsValueRef: object, in: context)
    }

    private static func copyToMalloc(_ data: Data) -> UnsafeMutableRawPointer {
        let bytes = malloc(max(data.count, 1))!
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
        return bytes
    }
}
