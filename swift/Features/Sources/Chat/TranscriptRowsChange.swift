import Foundation

extension TranscriptTableController {
    /// RowsChange is how the rows shown changed: not at all, some rows in place, rows inserted
    /// among the others, or rows gone or moved, which the document takes whole.
    enum RowsChange {
        case same
        case changed([Int])
        /// Rows inserted at a range of the new rows, and the rows of the others that changed.
        case inserted(Range<Int>, [Int])
        case replaced

        init(from old: [TranscriptRow], to new: [TranscriptRow]) {
            let shared = old.withUnsafeBufferPointer { left in
                new.withUnsafeBufferPointer { right in
                    left.baseAddress == right.baseAddress && left.count == right.count
                }
            }
            if shared {
                self = .same
                return
            }
            var prefix = 0
            while prefix < min(old.count, new.count), old[prefix].id == new[prefix].id { prefix += 1 }
            var suffix = 0
            while suffix < min(old.count, new.count) - prefix,
                old[old.count - 1 - suffix].id == new[new.count - 1 - suffix].id
            {
                suffix += 1
            }
            let differs = { (oldIndex: Int, newIndex: Int) in old[oldIndex] != new[newIndex] }
            if prefix == old.count, old.count == new.count {
                self = .changed(Self.changes(old[...], new[...], from: 0))
            } else if prefix + suffix == old.count, new.count > old.count {
                let inserted = prefix..<(new.count - suffix)
                let kept =
                    Self.changes(old[..<prefix], new[..<prefix], from: 0)
                    + (0..<suffix).compactMap { offset in
                        differs(old.count - 1 - offset, new.count - 1 - offset) ? new.count - 1 - offset : nil
                    }
                self = .inserted(inserted, kept)
            } else {
                self = .replaced
            }
        }

        /// The rows of two runs of the same length that differ, by their index from start. A run
        /// copied whole compares in one go of memory, a long one by halves, so a long conversation
        /// finds the few rows that changed without comparing them all.
        static func changes(_ old: ArraySlice<TranscriptRow>, _ new: ArraySlice<TranscriptRow>, from start: Int)
            -> [Int]
        {
            if SameStorage.same(old, new) { return [] }
            if old.count <= 64 {
                return zip(old.indices, new.indices).compactMap { left, right in
                    old[left] != new[right] ? start + (right - new.startIndex) : nil
                }
            }
            let half = old.count / 2
            let oldMiddle = old.startIndex + half
            let newMiddle = new.startIndex + half
            return changes(old[..<oldMiddle], new[..<newMiddle], from: start)
                + changes(old[oldMiddle...], new[newMiddle...], from: start + half)
        }
    }
}
