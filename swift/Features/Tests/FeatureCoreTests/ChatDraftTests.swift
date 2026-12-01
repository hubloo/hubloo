import Foundation
import Testing

@testable import FeatureCore

@MainActor @Suite struct ChatDraftTests {
    @Test func commandDOpensANewChatBesideTheActiveOne() throws {
        let navigation = Navigation(
            selection: .session("a"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])]))

        navigation.openDraft(machineID: "m", folder: "/dev/api")
        let draft = try #require(navigation.draft)
        #expect(draft.anchorSessionID == "a")
        #expect(draft.machineID == "m" && draft.folder == "/dev/api", "where its neighbour works")
        #expect(navigation.shownColumns == [.session("a"), .draft(draft), .session("b")])
        #expect(navigation.activeColumn == .draft(draft))
        #expect(navigation.inspectedSessionID == nil, "the chat beside has nothing to inspect yet")
        #expect(navigation.composerFocusRequest?.sessionID == draft.focusKey, "its field takes the focus")

        navigation.openDraft(machineID: "m", folder: "/elsewhere")
        #expect(navigation.draft == draft, "one chat beside at a time")
    }

    @Test func itsFirstMessageMakesItAChatOfTheGroup() throws {
        let navigation = Navigation(selection: .session("a"))
        navigation.openDraft(machineID: "m", folder: "/dev/api")
        let draft = try #require(navigation.draft)

        navigation.fillDraft(draft, with: "c")
        #expect(navigation.draft == nil)
        #expect(navigation.shownSessionIDs == ["a", "c"], "from a session alone, it forms the group")
        #expect(navigation.selection == .session("c"))
        #expect(navigation.lastPlaced?.sessionID == "c", "the window keeps its group in place")
        navigation.fillDraft(draft, with: "d")
        #expect(navigation.shownSessionIDs == ["a", "c"], "a chat beside fills once")
    }

    @Test func closingTheChatBesideGivesTheFocusBack() throws {
        let navigation = Navigation(selection: .session("a"))
        navigation.openDraft(machineID: nil, folder: nil)
        navigation.draftTexts["a"] = "Half a thought"
        navigation.closeDraft()
        #expect(navigation.draft == nil)
        #expect(navigation.draftTexts["a"] == nil, "closing it lets its text go")
        #expect(navigation.activeColumn == .session("a"))
        #expect(navigation.composerFocusRequest?.sessionID == "a")
    }

    @Test func theChatBesideWaitsBesideItsChatWithItsText() throws {
        let navigation = Navigation(selection: .session("a"))
        navigation.openDraft(machineID: nil, folder: nil)
        let draft = try #require(navigation.draft)
        navigation.draftTexts["a"] = "Half a thought"
        navigation.activate("a")
        #expect(navigation.activeColumn == .session("a"), "it stays while its neighbour is active")

        navigation.open("z")
        #expect(navigation.shownColumns == [.session("z")], "a click elsewhere hides it")
        navigation.startNewSession()
        navigation.open("a")
        #expect(navigation.shownColumns == [.session("a"), .draft(draft)], "it shows again beside its chat")
        #expect(navigation.draftTexts["a"] == "Half a thought")
    }

    @Test func commandDBesideAnotherChatKeepsTheTextOfTheFirst() throws {
        let navigation = Navigation(selection: .session("a"))
        navigation.openDraft(machineID: nil, folder: nil)
        navigation.draftTexts["a"] = "Half a thought"
        navigation.open("b")
        #expect(navigation.openDraft(machineID: nil, folder: nil))
        #expect(navigation.draft?.anchorSessionID == "b")
        #expect(navigation.draftTexts["a"] == "Half a thought", "⌘D beside a again brings it back")
    }

    @Test func aChatBesideLeavesWithItsSessionGone() {
        let navigation = Navigation(selection: .session("a"))
        navigation.openDraft(machineID: nil, folder: nil)
        navigation.draftTexts["a"] = "Half a thought"
        navigation.leave("a") { _ in nil }
        #expect(navigation.draft == nil)
        #expect(navigation.draftTexts["a"] == nil, "a session reopened gets no text back")
    }

    @Test func theTextOfAChatBesideNotShownLeavesWithItsSession() {
        let navigation = Navigation(selection: .session("a"))
        navigation.openDraft(machineID: nil, folder: nil)
        navigation.draftTexts["a"] = "Half a thought"
        navigation.open("b")
        navigation.openDraft(machineID: nil, folder: nil)
        navigation.leave("a") { _ in nil }
        #expect(navigation.draftTexts["a"] == nil)
        #expect(navigation.draft?.anchorSessionID == "b", "the chat beside of another session stays")
    }

    @Test func noChatBesideWithoutASessionOrRoom() {
        let none = Navigation()
        #expect(!none.openDraft(machineID: nil, folder: nil))
        #expect(none.draft == nil)

        let narrow = Navigation(selection: .session("a"))
        narrow.chatsThatFit = 1
        #expect(!narrow.openDraft(machineID: nil, folder: nil))
        #expect(narrow.draft == nil)
        #expect(!narrow.fits(chats: 2))
    }

    @Test func theKeysStepBetweenTheChatsUpToTheEnds() throws {
        let navigation = Navigation(
            selection: .session("a"), groups: ChatGroups([ChatGroup(id: "g", sessionIDs: ["a", "b"])]))
        navigation.openDraft(machineID: nil, folder: nil)
        let draft = try #require(navigation.draft)

        navigation.stepChat(.next)
        #expect(navigation.activeColumn == .session("b"))
        #expect(navigation.composerFocusRequest?.sessionID == "b")
        #expect(navigation.adjacentColumn(.next) == nil, "at the end")
        navigation.stepChat(.previous)
        #expect(navigation.activeColumn == .draft(draft))
        navigation.stepChat(.previous)
        #expect(navigation.activeColumn == .session("a"))
        navigation.stepChat(.previous)
        #expect(navigation.activeColumn == .session("a"))
    }

    @Test func onlyASessionThatFormsOrJoinsAGroupIsPlaced() {
        let navigation = Navigation(selection: .session("a"))
        navigation.place("b", beside: "a", side: .trailing)
        #expect(navigation.lastPlaced?.sessionID == "b")
        let placed = navigation.lastPlaced
        navigation.place("b", beside: "a", side: .leading)
        #expect(navigation.lastPlaced == placed, "a move within the group leaves the order alone")
    }
}
