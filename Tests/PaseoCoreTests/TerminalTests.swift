import Foundation
import Testing
@testable import PaseoCore

@Test func terminalKeysSendTheirBytes() {
    #expect(TerminalKey.escape.bytes(applicationCursor: false) == [0x1B])
    #expect(TerminalKey.tab.bytes(applicationCursor: false) == [0x09])
    #expect(TerminalKey.pipe.bytes(applicationCursor: false) == Array("|".utf8))
    #expect(TerminalKey.tilde.bytes(applicationCursor: true) == Array("~".utf8))
    #expect(TerminalKey.slash.bytes(applicationCursor: false) == Array("/".utf8))
}

@Test func arrowKeysFollowCursorKeyMode() {
    #expect(TerminalKey.up.bytes(applicationCursor: false) == Array("\u{1B}[A".utf8))
    #expect(TerminalKey.left.bytes(applicationCursor: false) == Array("\u{1B}[D".utf8))
    #expect(TerminalKey.up.bytes(applicationCursor: true) == Array("\u{1B}OA".utf8))
    #expect(TerminalKey.right.bytes(applicationCursor: true) == Array("\u{1B}OC".utf8))
    #expect(TerminalKey.down.repeats && !TerminalKey.escape.repeats)
}

@Test func cursorKeyModeTrackerFollowsDECCKM() {
    var tracker = CursorKeyModeTracker()
    tracker.consume(Array("hello\u{1B}[?1h".utf8))
    #expect(tracker.applicationCursor)
    tracker.consume(Array("\u{1B}[?1l".utf8))
    #expect(!tracker.applicationCursor)
    // Inside a parameter list (vim's enter sequence), and a different private mode alone.
    tracker.consume(Array("\u{1B}[?1049;1h".utf8))
    #expect(tracker.applicationCursor)
    tracker.consume(Array("\u{1B}[?1049l\u{1B}[?12h".utf8))
    #expect(tracker.applicationCursor)
    // A full reset.
    tracker.consume(Array("\u{1B}c".utf8))
    #expect(!tracker.applicationCursor)
    // Non-private `CSI 1 h` (IRM-like) doesn't count.
    tracker.consume(Array("\u{1B}[1h".utf8))
    #expect(!tracker.applicationCursor)
}

@Test func cursorKeyModeTrackerSpansChunks() {
    var tracker = CursorKeyModeTracker()
    for byte in Array("\u{1B}[?1h".utf8) { tracker.consume([byte]) }
    #expect(tracker.applicationCursor)
    tracker.consume(Array("\u{1B}[".utf8))
    tracker.consume(Array("?1".utf8))
    tracker.consume(Array("l".utf8))
    #expect(!tracker.applicationCursor)
}

@Test func terminalChunkKinds() {
    #expect(TerminalChunk(kind: "output", data: Data("a".utf8)) == .output(Data("a".utf8)))
    #expect(TerminalChunk(kind: "restore", data: Data("b".utf8)) == .restore(Data("b".utf8)))
    #expect(TerminalChunk(kind: "exit", data: Data()) == .exit(nil))
    #expect(TerminalChunk(kind: "exit", data: Data("gone".utf8)) == .exit("gone"))
}

@Test func batcherMergesOutputAndSchedulesOnce() {
    let batcher = TerminalStreamBatcher()
    #expect(batcher.append(.output(Data("a".utf8)), for: "t1"))
    #expect(!batcher.append(.output(Data("b".utf8)), for: "t1"))
    #expect(!batcher.append(.output(Data("x".utf8)), for: "t2"))
    let batch = batcher.drain()
    #expect(batch.map(\.id) == ["t1", "t2"])
    #expect(batch[0].chunks == [.output(Data("ab".utf8))])
    #expect(batch[1].chunks == [.output(Data("x".utf8))])
    // Drained: the next chunk schedules again.
    #expect(batcher.append(.output(Data("c".utf8)), for: "t1"))
}

@Test func batcherRestoreDropsEarlierPendingOutput() {
    let batcher = TerminalStreamBatcher()
    _ = batcher.append(.output(Data("old".utf8)), for: "t")
    _ = batcher.append(.restore(Data("screen".utf8)), for: "t")
    _ = batcher.append(.output(Data("new".utf8)), for: "t")
    _ = batcher.append(.exit(nil), for: "t")
    #expect(batcher.drain()[0].chunks == [.restore(Data("screen".utf8)), .output(Data("new".utf8)), .exit(nil)])
}

@Test func controlMapsTheLetterAnInputMethodWouldCompose() {
    #expect(TerminalKey.control("c") == 0x03)
    #expect(TerminalKey.control("C") == 0x03)
    #expect(TerminalKey.control("d") == 0x04)
    #expect(TerminalKey.control("[") == 0x1B)
    #expect(TerminalKey.control(" ") == 0x00)
    #expect(TerminalKey.control("?") == 0x7F)
    #expect(TerminalKey.control("1") == nil)
    #expect(TerminalKey.control("cd") == nil)
    #expect(TerminalKey.control("吃") == nil)
}
