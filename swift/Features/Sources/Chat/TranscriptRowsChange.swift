import Foundation

extension TranscriptTableController {
    /// RowsChange is how the rows shown changed: not at all, some rows in place, rows inserted
    /// among the others, a few rows in a row replaced by others, as when a message leaves the
    /// queue for its place in the conversation, or rows gone or moved, which the document takes
    /// whole.
    enum RowsChange {
        case same
        case changed([Int])
        /// Rows inserted at a range of the new rows, and the rows of the others that changed.
        case inserted(Range<Int>, [Int])
        /// The old rows of a range replaced by the new rows of another, starting at the same
        /// index, and the rows of the others that changed.
        case spliced(removed: Range<Int>, inserted: Range<Int>, [Int])
        case replaced

        /// The most old rows a splice replaces: more than a few, the document takes the rows whole.
        static let splicedLimit = 64

        /// How the rows changed, the first knownSame rows known to be the same in both.
        init(from old: [TranscriptRow], to new: [TranscriptRow], knownSame: Int = 0) {
            let shared = old.withUnsafeBufferPointer { left in
                new.withUnsafeBufferPointer { right in
                    left.baseAddress == right.baseAddress && left.count == right.count
                }
            }
            if shared {
                self = .same
                return
            }
            let known = min(knownSame, old.count, new.count)
            var prefix = known
            while prefix < min(old.count, new.count), old[prefix].id == new[prefix].id { prefix += 1 }
            var suffix = 0
            while suffix < min(old.count, new.count) - prefix,
                old[old.count - 1 - suffix].id == new[new.count - 1 - suffix].id
            {
                suffix += 1
            }
            let differs = { (oldIndex: Int, newIndex: Int) in old[oldIndex] != new[newIndex] }
            if prefix == old.count, old.count == new.count {
                self = .changed(Self.changes(old[known...], new[known...], from: known))
            } else if prefix + suffix <= old.count, old.count - prefix - suffix <= Self.splicedLimit {
                let inserted = prefix..<(new.count - suffix)
                let kept =
                    Self.changes(old[known..<prefix], new[known..<prefix], from: known)
                    + (0..<suffix).compactMap { offset in
                        differs(old.count - 1 - offset, new.count - 1 - offset) ? new.count - 1 - offset : nil
                    }
                if prefix + suffix == old.count, new.count > old.count {
                    self = .inserted(inserted, kept)
                } else {
                    self = .spliced(removed: prefix..<(old.count - suffix), inserted: inserted, kept)
                }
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

extension TranscriptTableController {
    /// Gives the document the rows as they changed, with the heights of the rows laid out again, and
    /// forgets what the rows gone left.
    func place(_ change: RowsChange, from old: [TranscriptRow], to shown: [TranscriptRow], heights: [(Int, CGFloat)]) {
        switch change {
        case .inserted(let range, _):
            document.insert(shown[range].map(\.id), heights: shown[range].map { height(of: $0) }, at: range.lowerBound)
            document.setHeights(heights.filter { !range.contains($0.0) })
        case .spliced(let removed, let inserted, _):
            document.replace(removed, with: shown[inserted].map(\.id), heights: shown[inserted].map { height(of: $0) })
            document.setHeights(heights.filter { !inserted.contains($0.0) })
            forget(old[removed], keeping: Set(shown[inserted].map(\.id)))
        case .replaced:
            placeRows()
            prune(keeping: Set(shown.map(\.id)), previous: Set(old.map(\.id)))
        case .same, .changed:
            document.setHeights(heights)
        }
    }

    /// Forgets what rows gone from the conversation left, but those kept: their layouts, memos and
    /// views of their own.
    func forget(_ gone: ArraySlice<TranscriptRow>, keeping kept: Set<String>) {
        for row in gone where !kept.contains(row.id) {
            staleIDs.remove(row.id)
            infos[row.id] = nil
            cache.remove(row.id)
            memos[row.id] = nil
            lastRendered[row.id] = nil
            let keys: [String] =
                switch row {
                case .tools(_, let entries): entries.map { "detail:\($0.id)" }
                case .queued: [row.id]
                default: []
                }
            for key in keys {
                hosted[key] = nil
                hostedHeights[key] = nil
            }
        }
    }
}
