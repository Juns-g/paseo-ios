import Foundation

/// The displayed rows of one agent's timeline, ordered by seq with unique ids.
/// Live batches replace rows in place (stable ids keep SwiftUI diffs cheap);
/// older pages are prepended; a new epoch replaces everything.
public struct TimelineBuffer: Codable, Equatable, Sendable {
    public private(set) var epoch: String
    public private(set) var rows: [TimelineRow]
    public private(set) var hasOlder: Bool

    public init(epoch: String = "", rows: [TimelineRow] = [], hasOlder: Bool = false) {
        self.epoch = epoch
        self.rows = []
        self.hasOlder = hasOlder
        insert(rows)
    }

    public mutating func reset(epoch: String, rows: [TimelineRow], hasOlder: Bool) {
        self = TimelineBuffer(epoch: epoch, rows: rows, hasOlder: hasOlder)
    }

    /// Adds an older page; rows already shown win over their older copies.
    public mutating func prepend(_ older: [TimelineRow], hasOlder: Bool) {
        self.hasOlder = hasOlder
        let known = Set(rows.map(\.id))
        insert(older.filter { !known.contains($0.id) })
    }

    /// Applies a live batch. Batches from another epoch are stale and ignored.
    /// Returns whether anything changed.
    @discardableResult
    public mutating func upsert(_ batch: [TimelineRow], epoch: String) -> Bool {
        guard epoch == self.epoch else { return false }
        var changed = false
        var fresh: [TimelineRow] = []
        var positions: [String: Int] = [:]
        // Live rows are near the end; index only the tail we might touch.
        let window = max(0, rows.count - 256)
        for index in window..<rows.count { positions[rows[index].id] = index }
        for row in batch {
            if let index = positions[row.id] ?? rows.firstIndex(where: { $0.id == row.id }) {
                if rows[index] != row {
                    rows[index] = row
                    changed = true
                }
            } else if let index = fresh.firstIndex(where: { $0.id == row.id }) {
                fresh[index] = row
            } else {
                fresh.append(row)
            }
        }
        if !fresh.isEmpty {
            insert(fresh)
            changed = true
        }
        return changed
    }

    /// The newest rows only, for the on-disk cache.
    public func tail(_ count: Int) -> TimelineBuffer {
        TimelineBuffer(epoch: epoch, rows: Array(rows.suffix(count)), hasOlder: hasOlder || rows.count > count)
    }

    private mutating func insert(_ new: [TimelineRow]) {
        for row in new.sorted(by: { $0.seq < $1.seq }) {
            if let last = rows.last, last.seq >= row.seq {
                let index = rows.partitionIndex { $0.seq >= row.seq }
                if rows.indices.contains(index), rows[index].id == row.id {
                    rows[index] = row
                } else {
                    rows.insert(row, at: index)
                }
            } else {
                rows.append(row)
            }
        }
    }
}

private extension Array {
    /// First index whose element satisfies `predicate`, which must be monotonic over the array.
    func partitionIndex(where predicate: (Element) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if predicate(self[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
