import Foundation

/// RowList is the rows of a conversation, held in chunks of a fixed size rather than in one array:
/// the rows built again as an item comes change the last rows alone, and the new version shares
/// every other chunk with the one before. One array would be copied whole at each item, then the
/// former one released, tens of thousands of rows each time; a chunk is a thousand rows at most.
/// Rows put before the first, as the older rows the background laid out, fill the first chunk from
/// its start.
public struct RowList: RandomAccessCollection, Sendable {
    /// The rows of a chunk, as a power of two.
    static let chunkShift = 10
    static let chunkSize = 1 << chunkShift

    /// The chunks, none empty: the first holds up to chunkSize rows, each one after it chunkSize,
    /// but the last, which holds up to chunkSize.
    private(set) var chunks: [[TranscriptRow]] = []
    /// The number of rows of the first chunk.
    private var firstCount = 0
    /// The number of rows.
    public private(set) var count = 0

    /// A list holding no row.
    public init() {}

    /// A list of rows, in their order.
    public init(_ rows: some Collection<TranscriptRow>) {
        append(contentsOf: rows)
    }

    public var startIndex: Int { 0 }
    public var endIndex: Int { count }

    /// The row at position.
    public subscript(position: Int) -> TranscriptRow {
        let (chunk, offset) = location(of: position)
        return chunks[chunk][offset]
    }

    /// The chunk of the row at position, and its index in that chunk.
    func location(of position: Int) -> (chunk: Int, offset: Int) {
        if position < firstCount { return (0, position) }
        let rest = position - firstCount
        return (1 + rest >> Self.chunkShift, rest & (Self.chunkSize - 1))
    }

    /// The rows the chunks have room for, those they hold included.
    var capacity: Int { chunks.reduce(0) { $0 + $1.capacity } }

    /// Puts a row after the others.
    public mutating func append(_ row: TranscriptRow) {
        if let last = chunks.indices.last, chunks[last].count < Self.chunkSize {
            makeRoom(in: last, for: chunks[last].count + 1)
            chunks[last].append(row)
            if last == 0 { firstCount += 1 }
        } else {
            chunks.append([row])
            if chunks.count == 1 { firstCount = 1 }
        }
        count += 1
    }

    /// Puts rows after the others.
    public mutating func append<Rows: Collection<TranscriptRow>>(contentsOf rows: Rows) {
        var rest = rows[...]
        while !rest.isEmpty {
            let room = chunks.last.map { Self.chunkSize - $0.count } ?? 0
            let part = rest.prefix(room > 0 ? room : Self.chunkSize)
            if room > 0 {
                makeRoom(in: chunks.count - 1, for: Self.chunkSize - room + part.count)
                chunks[chunks.count - 1].append(contentsOf: part)
            } else {
                chunks.append(Array(part))
            }
            if chunks.count == 1 { firstCount += part.count }
            count += part.count
            rest = rest.dropFirst(part.count)
        }
    }

    /// Puts rows before the first: they fill the first chunk from its start, then chunks of their
    /// own before it.
    public mutating func prepend(contentsOf rows: some BidirectionalCollection<TranscriptRow>) {
        guard !chunks.isEmpty else { return append(contentsOf: rows) }
        var rest = rows[...]
        let filling = rest.suffix(Self.chunkSize - firstCount)
        makeRoom(in: 0, for: firstCount + filling.count)
        chunks[0].insert(contentsOf: filling, at: 0)
        firstCount += filling.count
        count += filling.count
        rest = rest.dropLast(filling.count)
        var front: [[TranscriptRow]] = []
        while !rest.isEmpty {
            let part = rest.suffix(Self.chunkSize)
            front.append(Array(part))
            count += part.count
            rest = rest.dropLast(part.count)
        }
        guard !front.isEmpty else { return }
        chunks.insert(contentsOf: front.reversed(), at: 0)
        firstCount = chunks[0].count
    }

    /// Makes room in a chunk for count rows, by doubling as an array grows but never past the
    /// rows of a chunk: an array left to grow on its own takes room for half as many rows again,
    /// which no row ever takes, as the rows above fill the first chunk page after page.
    private mutating func makeRoom(in chunk: Int, for count: Int) {
        let capacity = chunks[chunk].capacity
        guard count > capacity else { return }
        chunks[chunk].reserveCapacity(Swift.min(Swift.max(count, 2 * capacity), Self.chunkSize))
    }

    /// Drops the rows from position on.
    public mutating func removeRows(from position: Int) {
        guard position < count else { return }
        guard position > 0 else { return self = RowList() }
        let (chunk, offset) = location(of: position)
        if offset == 0 {
            chunks.removeSubrange(chunk...)
        } else {
            chunks.removeSubrange((chunk + 1)...)
            chunks[chunk].removeSubrange(offset...)
            if chunk == 0 { firstCount = offset }
        }
        count = position
    }

    /// Whether the list is a copy of other, neither changed since: their chunks are the same in
    /// memory.
    func isCopy(of other: RowList) -> Bool {
        count == other.count
            && chunks.withUnsafeBufferPointer { left in
                other.chunks.withUnsafeBufferPointer { right in left.baseAddress == right.baseAddress }
            }
    }

    /// Run is a run of rows of two lists from the same index on, held in one chunk of each.
    struct Run {
        let old: ArraySlice<TranscriptRow>
        let new: ArraySlice<TranscriptRow>
        /// The index of the first row of the run.
        let start: Int
    }

    /// The runs of rows a range of two lists holds, each in one chunk of each list, so that rows
    /// copied from the same chunk compare in one go of memory.
    static func runs(_ old: RowList, _ new: RowList, in range: Range<Int>) -> [Run] {
        var runs: [Run] = []
        var index = range.lowerBound
        while index < range.upperBound {
            let (oldChunk, oldOffset) = old.location(of: index)
            let (newChunk, newOffset) = new.location(of: index)
            let length = Swift.min(
                old.chunks[oldChunk].count - oldOffset, new.chunks[newChunk].count - newOffset,
                range.upperBound - index)
            runs.append(
                Run(
                    old: old.chunks[oldChunk][oldOffset..<(oldOffset + length)],
                    new: new.chunks[newChunk][newOffset..<(newOffset + length)], start: index))
            index += length
        }
        return runs
    }
}
