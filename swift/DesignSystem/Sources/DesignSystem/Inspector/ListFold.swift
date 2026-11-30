/// How many rows of a list are shown, and how many are folded behind its footer.
public struct ListFold: Equatable, Sendable {
    /// The number of rows shown.
    public let visibleCount: Int
    /// The number of rows behind the footer, 0 when everything is shown.
    public let hiddenCount: Int
    /// Whether the list has a footer at all: to unfold it, or to fold it back.
    public let isFoldable: Bool

    /// The fold of a list of `count` rows that shows `limit` rows at most until it is expanded.
    public init(count: Int, limit: Int, isExpanded: Bool) {
        let count = max(count, 0)
        let limit = max(limit, 0)
        isFoldable = count > limit
        visibleCount = isFoldable && !isExpanded ? limit : count
        hiddenCount = count - visibleCount
    }
}
