import Foundation
import Testing

@testable import Kit

/// How the lists of items tell what changed since a revision: the items inserted or replaced and the
/// pages put before the others, or nothing known once a list was set whole.
@MainActor
@Suite struct ItemListsTests {
    private let list = ItemList(sessionID: "ses_1", scope: .main)

    private func lists(_ positions: ClosedRange<Int>) -> ItemLists {
        var lists = ItemLists()
        lists[list] = positions.map { item("itm_\($0)", at: Int64($0)) }
        return lists
    }

    @Test func tellsTheFirstItemChangedSinceARevision() throws {
        var lists = lists(1...10)
        let start = try #require(lists.revision(of: list))
        #expect(lists.change(of: list, since: start) == ItemsChange(prepended: 0, changedFrom: nil))
        lists.upsert(item("itm_11", at: 11), in: list)
        lists.upsert(item("itm_12", at: 12), in: list)
        #expect(lists.change(of: list, since: start) == ItemsChange(prepended: 0, changedFrom: 10))
        // An item replaced before them.
        lists.upsert(item("itm_4", at: 4), in: list)
        #expect(lists.change(of: list, since: start) == ItemsChange(prepended: 0, changedFrom: 3))
        #expect(lists.revision(of: list) != start)
    }

    @Test func shiftsWhatChangedPastAPagePutBefore() throws {
        var lists = lists(11...20)
        let start = try #require(lists.revision(of: list))
        lists.upsert(item("itm_21", at: 21), in: list)
        lists.prepend((1...10).map { item("itm_\($0)", at: Int64($0)) }, in: list)
        #expect(lists.change(of: list, since: start) == ItemsChange(prepended: 10, changedFrom: 20))
        #expect(lists[list]?.map(\.position) == (1...21).map(Int64.init))
    }

    @Test func replacesAnItemHeldElsewhereThanItsPosition() {
        // The ids held are known from the first item that comes, and follow the list as it is set
        // whole or a page comes before it: an id held is replaced wherever it stands, a new one
        // inserted at its position.
        let lists = lists(11...20)
        lists.upsert(item("itm_12", at: 40, text: "moved"), in: list)
        lists.upsert(item("itm_21", at: 21), in: list)
        lists.prepend((1...10).map { item("itm_\($0)", at: Int64($0)) }, in: list)
        lists.upsert(item("itm_3", at: 50, text: "moved"), in: list)
        lists.upsert(item("itm_22", at: 22), in: list)
        #expect(lists[list]?.map(\.id) == (1...22).map { "itm_\($0)" })
        #expect(lists[list]?[2].agentText.text == "moved")
        #expect(lists[list]?[11].agentText.text == "moved")

        lists[list] = [item("itm_a", at: 1), item("itm_b", at: 2)]
        lists.upsert(item("itm_a", at: 9, text: "moved"), in: list)
        lists.upsert(item("itm_c", at: 3), in: list)
        #expect(lists[list]?.map(\.id) == ["itm_a", "itm_b", "itm_c"])
        #expect(lists[list]?.first?.agentText.text == "moved")
    }

    @Test func knowsNothingOnceAListIsSetWholeOrItsEditsAreLetGo() throws {
        var lists = lists(1...10)
        let start = try #require(lists.revision(of: list))
        lists[list] = (1...10).map { item("itm_\($0)", at: Int64($0)) }
        #expect(lists.change(of: list, since: start) == nil)
        let set = try #require(lists.revision(of: list))
        for position in 11...(11 + ItemLists.remembered) {
            lists.upsert(item("itm_\(position)", at: Int64(position)), in: list)
        }
        #expect(lists.change(of: list, since: set) == nil, "more edits than a list remembers")
        lists[list] = nil
        #expect(lists.revision(of: list) == nil)
    }
}
