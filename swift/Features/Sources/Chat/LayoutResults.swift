import DesignSystem
import Foundation
import Synchronization

/// LayoutResults collects the layouts of a batch, each written by one thread at its index, and the
/// indices of the rows whose Markdown was not at hand.
final class LayoutResults: @unchecked Sendable {
    private var slots: [RowLayout?]
    private var missedIndices: Set<Int> = []
    private let lock = NSLock()

    init(count: Int) {
        slots = Array(repeating: nil, count: count)
    }

    func set(_ layout: RowLayout, at index: Int) {
        lock.withLock { slots[index] = layout }
    }

    /// Notes that the row at index asked for a Markdown not at hand.
    func miss(at index: Int) {
        _ = lock.withLock { missedIndices.insert(index) }
    }

    var layouts: [RowLayout] {
        lock.withLock { slots.map { $0 ?? .empty(width: 0) } }
    }

    /// The indices of the rows that asked for a Markdown not at hand.
    var missed: Set<Int> {
        lock.withLock { missedIndices }
    }
}

/// WidthChanges counts the new widths of the conversation, a new zoom among them, which a batch
/// laid out away from the view reads as it runs: one that comes stops it, so the rows in view, laid
/// out again at once, wait for nothing.
final class WidthChanges: Sendable {
    private let count = Atomic<Int>(0)

    /// The new widths so far.
    var current: Int { count.load(ordering: .relaxed) }

    /// Counts a new width.
    func advance() {
        count.add(1, ordering: .relaxed)
    }
}

/// LayoutCache keeps the layouts of the rows last used, by row and version, at most `capacity`
/// of them: the rows in view and near it, which the background brings, and a few more.
struct LayoutCache {
    static let capacity = 256

    private struct Entry {
        let layout: RowLayout
        let version: Int
        var stamp: Int
    }

    private var entries: [String: Entry] = [:]
    private var clock = 0

    var count: Int { entries.count }

    /// The layout of a row at a version, marked as just used.
    mutating func layout(for id: String, version: Int) -> RowLayout? {
        guard let entry = entries[id], entry.version == version else { return nil }
        clock += 1
        entries[id]?.stamp = clock
        return entry.layout
    }

    /// Keeps a layout, letting go of the one used longest ago past the capacity.
    mutating func insert(_ layout: RowLayout, for id: String, version: Int) {
        clock += 1
        entries[id] = Entry(layout: layout, version: version, stamp: clock)
        if entries.count > Self.capacity, let oldest = entries.min(by: { $0.value.stamp < $1.value.stamp })?.key {
            entries[oldest] = nil
        }
    }

    mutating func remove(_ id: String) {
        entries[id] = nil
    }

    /// The layouts kept by the id of their row, with their versions, without marking them used.
    var kept: [String: (layout: RowLayout, version: Int)] {
        entries.mapValues { ($0.layout, $0.version) }
    }
}
