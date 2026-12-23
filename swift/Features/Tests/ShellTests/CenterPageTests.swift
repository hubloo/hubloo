import DesignSystem
import FeatureCore
import Testing

@testable import Shell

/// The way a chat comes in, by what it takes the place of.
@MainActor @Suite struct CenterPageTests {
    private let navigation = Navigation(groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["c", "d"])]))

    init() { navigation.visibleSessionIDs = ["a", "b", "d"] }

    private func slide(_ old: CenterPage, _ new: CenterPage) -> PageSlide? {
        CenterPage.slide(from: old, to: new, in: navigation)
    }

    @Test func aChatComesInAlongTheListOfTheSidebar() {
        #expect(slide(.chats("a"), .chats("b")) == .forward)
        #expect(slide(.chats("b"), .chats("a")) == .backward)
        #expect(slide(.chats("b"), .chats("g")) == .forward, "a group stands where its active chat does")
        #expect(slide(.chats("g"), .chats("a")) == .backward)
        #expect(slide(.chats("a"), .chats("found")) == .forward, "one no list shows is further")
    }

    @Test func aChatComesBackFromTheTasks() {
        #expect(slide(.tasks, .chats("a")) == .backward)
    }

    @Test func theChatOfAFirstMessageShowsUnderIt() {
        #expect(slide(.newSession, .chats("a")) == .forward)
        navigation.newSessionHandsOver = true
        #expect(slide(.newSession, .chats("a")) == nil)
    }

    @Test func whatIsNoChatComesInOnItsOwn() {
        #expect(slide(.chats("a"), .tasks) == nil)
        #expect(slide(.chats("a"), .newSession) == nil)
    }
}
