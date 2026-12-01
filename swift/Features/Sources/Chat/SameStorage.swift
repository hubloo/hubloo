import Foundation

/// SameStorage tells, in one comparison of memory, that two runs of values were copied from the
/// same values: a copy keeps the bytes of a value, the references to the storage of its strings and
/// arrays included. A long conversation compares its rows and its items this way at each change,
/// rather than value by value. Equal values held in other storage compare unequal: the caller then
/// takes the slow way, never the wrong one.
enum SameStorage {
    static func same<Element>(_ left: ArraySlice<Element>, _ right: ArraySlice<Element>) -> Bool {
        guard left.count == right.count else { return false }
        return left.withUnsafeBytes { leftBytes in
            right.withUnsafeBytes { rightBytes in
                guard leftBytes.count == rightBytes.count else { return false }
                guard let leftBase = leftBytes.baseAddress, let rightBase = rightBytes.baseAddress else { return true }
                return leftBase == rightBase || memcmp(leftBase, rightBase, leftBytes.count) == 0
            }
        }
    }
}
