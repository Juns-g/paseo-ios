import Testing
@testable import PaseoCore

private func row(_ seq: Int, _ text: String = "", kind: TimelineRow.Kind = .assistant) -> TimelineRow {
    TimelineRow(id: String(seq), seq: seq, kind: kind, text: text, time: 0)
}

@Test func liveBatchReplacesRowsInPlaceAndAppendsNewOnes() {
    var buffer = TimelineBuffer(epoch: "e1", rows: [row(1, "hi", kind: .user), row(2, "Hel")], hasOlder: false)
    let changed = buffer.upsert([row(2, "Hello"), row(5, "tool", kind: .tool)], epoch: "e1")
    #expect(changed)
    #expect(buffer.rows.map(\.id) == ["1", "2", "5"])
    #expect(buffer.rows[1].text == "Hello")
}

@Test func outOfOrderRowsAreInsertedBySeq() {
    var buffer = TimelineBuffer(epoch: "e1", rows: [row(1), row(10)], hasOlder: false)
    buffer.upsert([row(12), row(4)], epoch: "e1")
    #expect(buffer.rows.map(\.seq) == [1, 4, 10, 12])
}

@Test func duplicateIdsInOneBatchKeepTheLastVersion() {
    var buffer = TimelineBuffer(epoch: "e1")
    buffer.upsert([row(3, "a"), row(3, "ab")], epoch: "e1")
    #expect(buffer.rows == [row(3, "ab")])
}

@Test func batchesFromAnotherEpochAreIgnored() {
    var buffer = TimelineBuffer(epoch: "e2", rows: [row(1)], hasOlder: false)
    let changed = buffer.upsert([row(2)], epoch: "e1")
    #expect(!changed)
    #expect(buffer.rows.map(\.seq) == [1])
}

@Test func olderPagePrependsWithoutOverwritingShownRows() {
    var buffer = TimelineBuffer(epoch: "e1", rows: [row(5, "live"), row(6)], hasOlder: true)
    buffer.prepend([row(2), row(3), row(5, "stale")], hasOlder: false)
    #expect(buffer.rows.map(\.seq) == [2, 3, 5, 6])
    #expect(buffer.rows[2].text == "live")
    #expect(!buffer.hasOlder)
}

@Test func unchangedBatchReportsNoChange() {
    var buffer = TimelineBuffer(epoch: "e1", rows: [row(1, "x")], hasOlder: false)
    let changed = buffer.upsert([row(1, "x")], epoch: "e1")
    #expect(!changed)
}

@Test func tailKeepsNewestRowsAndMarksOlder() {
    let buffer = TimelineBuffer(epoch: "e1", rows: (1...5).map { row($0) }, hasOlder: false)
    let tail = buffer.tail(2)
    #expect(tail.rows.map(\.seq) == [4, 5])
    #expect(tail.hasOlder)
}
