import FeatureCore
import Foundation
import Testing

@testable import Shell

@MainActor @Suite struct ChatDropLandingTests {
    @Test func onlyASessionThatJoinsAGroupKeepsItsRowInPlace() {
        let navigation = Navigation(
            selection: .session("b"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["d", "b"])]))
        var kept: [String] = []

        ChatDrop.land("b", beside: "d", side: .leading, in: navigation) { kept.append($0) }
        #expect(navigation.groups.group(id: "g")?.sessionIDs == ["b", "d"])
        #expect(kept.isEmpty, "a move within the group leaves the order alone")

        ChatDrop.land("e", beside: "d", side: .trailing, in: navigation) { kept.append($0) }
        ChatDrop.land("a", beside: "z", side: .leading, in: navigation) { kept.append($0) }
        #expect(kept == ["e", "a"], "a session that grows or forms a group keeps its row in place")
    }
}

@Suite struct ChatDropTests {
    private let groups = ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])])
    private let roomy = { (_: Int) in true }

    @Test func aDropSaysWhatItDoes() {
        #expect(ChatDropOutcome.of("c", beside: "z", side: .trailing, groups: groups, fits: roomy) == .place(.create))
        #expect(ChatDropOutcome.of("c", beside: "a", side: .leading, groups: groups, fits: roomy) == .place(.add))
        #expect(ChatDropOutcome.of("a", beside: "b", side: .trailing, groups: groups, fits: roomy) == .place(.move))
        #expect(
            ChatDropOutcome.of("a", beside: "b", side: .leading, groups: groups, fits: roomy) == nil, "already there")
        #expect(ChatDropOutcome.of("a", beside: "a", side: .leading, groups: groups, fits: roomy) == nil, "itself")
    }

    @Test func aDropTheScreenHasNoRoomForIsRefused() {
        let twoAtMost = { (chats: Int) in chats <= 2 }
        let refused = ChatDropOutcome.of("c", beside: "a", side: .trailing, groups: groups, fits: twoAtMost)
        #expect(refused == .noRoom)
        #expect(refused?.isRefused == true)
        #expect(
            ChatDropOutcome.of("a", beside: "b", side: .trailing, groups: groups, fits: twoAtMost) == .place(.move),
            "a move adds no chat")
        #expect(
            ChatDropOutcome.of("c", beside: "z", side: .trailing, groups: groups, fits: twoAtMost) == .place(.create))
    }

    @Test func eachOutcomeHasItsWords() {
        let outcomes: [ChatDropOutcome] = [.place(.create), .place(.add), .place(.move), .noRoom]
        #expect(Set(outcomes.map(\.label)).count == outcomes.count)
        #expect(ChatDropOutcome.noRoom.label == "No room")
        #expect(!ChatDropOutcome.place(.add).isRefused)
    }

    @Test func theHalfOfAChatIsTheSideADropLandsOn() {
        #expect(ChatDropOutcome.side(at: 10, width: 400) == .leading)
        #expect(ChatDropOutcome.side(at: 199, width: 400) == .leading)
        #expect(ChatDropOutcome.side(at: 200, width: 400) == .trailing)
    }
}
