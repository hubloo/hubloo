import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import SwiftProtobuf
import SwiftUI
import Testing

@testable import Sidebar

private let now = Date(timeIntervalSince1970: 1_000_000)

private func session(
    _ id: String, cwd: String = "/dev/api", unread: Bool = false, archived: Bool = false, minutesAgo: Double = 0,
    createdMinutesAgo: Double? = nil
) -> Hubloo_V1_Session {
    PreviewFixtures.session(
        id, "Title \(id)", cwd: cwd, state: .done, unread: unread, archived: archived, minutesAgo: minutesAgo,
        createdMinutesAgo: createdMinutesAgo, now: now)
}

/// folders are the folders of the user for the paths given, on the machine of the fixtures, in their
/// order, each known by its path.
private func folders(_ paths: [String]) -> FolderList {
    FolderList(
        folders: paths.map {
            Folder(
                id: $0, name: FolderPath.name(of: $0) ?? $0, paths: [PreviewFixtures.machineID: $0],
                created: now.addingTimeInterval(-3600))
        })
}

private func order(sessions: [String] = []) -> ManualOrder {
    var order = ManualOrder()
    order.sessions = sessions
    return order
}

@Suite struct SidebarListsTests {
    private let sessions = [
        session("a", cwd: "/dev/api", minutesAgo: 1, createdMinutesAgo: 50),
        session("b", cwd: "/dev/landing", minutesAgo: 30, createdMinutesAgo: 40),
        session("c", cwd: "/dev/api", minutesAgo: 10, createdMinutesAgo: 5),
        session("archived", archived: true, minutesAgo: 0, createdMinutesAgo: 0),
    ]

    @Test func listsInProgressInTheManualOrderTheNewOnTop() {
        let listed = SidebarLists.inProgress(sessions, order: order(sessions: ["b", "a"]))
        #expect(listed.map(\.id) == ["c", "b", "a"])
    }

    @Test func showsAnImportedSessionOnlyOnceRelaunched() {
        var imported = session("imported", archived: true, minutesAgo: 0, createdMinutesAgo: 0)
        imported.imported = true
        var relaunched = session("relaunched", minutesAgo: 0, createdMinutesAgo: 90_000)
        relaunched.imported = true
        let all = sessions + [imported, relaunched]

        #expect(SidebarLists.inProgress(all, order: order()).map(\.id).contains("relaunched"))
        #expect(!SidebarLists.inProgress(all, order: order()).map(\.id).contains("imported"))
        #expect(!SidebarLists.recents(all).map(\.id).contains("imported"))
        let lookup = FolderLookup(folders: folders(["/dev/api"]))
        #expect(SidebarLists.folders([imported], lookup: lookup).allSatisfy { $0.sessions.isEmpty })
    }

    @Test func putsASessionTheAppRelaunchedOnTopAtTheTimeOfItsRelaunch() {
        var relaunched = session("relaunched", minutesAgo: 0, createdMinutesAgo: 90_000)
        relaunched.imported = true
        var order = order()
        order.relaunches["relaunched"] = now.addingTimeInterval(-3 * 60)
        let newer = session("newer", minutesAgo: 30, createdMinutesAgo: 1)

        #expect(SidebarLists.inProgress(sessions + [relaunched], order: order).map(\.id).first == "relaunched")
        let listed = SidebarLists.inProgress(sessions + [relaunched, newer], order: order).map(\.id)
        #expect(Array(listed.prefix(2)) == ["newer", "relaunched"])

        relaunched.updateTime = Google_Protobuf_Timestamp(date: now)
        #expect(SidebarLists.inProgress(sessions + [relaunched, newer], order: order).map(\.id) == listed)
    }

    @Test func leavesTheSubAgentsToTheChat() {
        var agent = session("agent", minutesAgo: 0, createdMinutesAgo: 0)
        agent.parentSessionID = "a"
        let all = sessions + [agent]
        #expect(!SidebarLists.inProgress(all, order: order()).map(\.id).contains("agent"))
        #expect(!SidebarLists.recents(all).map(\.id).contains("agent"))
    }

    @Test func listsTheRecentsByTime() {
        #expect(SidebarLists.recents(sessions).map(\.id) == ["a", "c", "b"])
    }

    @Test func listsTheFoldersInTheOrderOfTheirList() {
        let listed = SidebarLists.folders(
            sessions, lookup: FolderLookup(folders: folders(["/dev/landing", "/dev/empty", "/dev/api"])))
        #expect(listed.map(\.name) == ["landing", "empty", "api"])
        #expect(listed.map(\.sessions.count) == [1, 0, 2])
    }

    @Test func listsTheSessionsOfAFolder() {
        let listed = SidebarLists.sessions(
            ofFolder: "/dev/api", in: sessions, order: order(sessions: ["a", "c"]),
            lookup: FolderLookup(folders: folders(["/dev/api"])))
        #expect(listed.map(\.id) == ["a", "c"])
    }

    @Test func keepsTheOpenFolderUntilItIsRemoved() {
        var list = folders(["/dev/api", "/dev/empty"])
        #expect(SidebarLists.openFolder("/dev/empty", in: list) == "/dev/empty", "a folder without sessions")
        #expect(SidebarLists.openFolder(nil, in: list) == nil)
        list.remove("/dev/empty")
        #expect(SidebarLists.openFolder("/dev/empty", in: list) == nil)
    }

    @Test func stepsThroughWhatTheViewLists() {
        let manual = order(sessions: ["a", "b", "c"])
        let lookup = FolderLookup(folders: folders(["/dev/api"]))
        #expect(
            SidebarLists.visibleSessionIDs(mode: .recents, openFolder: nil, sessions: sessions, order: manual) == [
                "a", "c", "b",
            ])
        #expect(
            SidebarLists.visibleSessionIDs(
                mode: .folders, openFolder: "/dev/api", sessions: sessions, order: manual, lookup: lookup)
                == ["a", "c"])
        #expect(
            SidebarLists.visibleSessionIDs(mode: .search, openFolder: nil, sessions: sessions, order: manual) == [
                "a", "b", "c",
            ])
        #expect(
            SidebarLists.visibleSessionIDs(mode: .folders, openFolder: nil, sessions: sessions, order: manual) == [
                "a", "b", "c",
            ])
    }

    @Test func selectsTheFolderOfTheOpenChat() {
        let lookup = FolderLookup(folders: folders(["/dev/api", "/dev/landing"]))
        #expect(SidebarLists.selectedFolder(of: "b", in: sessions, lookup: lookup) == "/dev/landing")
        #expect(SidebarLists.selectedFolder(of: "gone", in: sessions, lookup: lookup) == nil)
        #expect(SidebarLists.selectedFolder(of: nil, in: sessions, lookup: lookup) == nil)
    }
}

@MainActor @Suite struct SessionActionTests {
    @Test func offersTheActionsThatApplyToTheSession() {
        #expect(
            SessionAction.available(for: session("a", unread: true)) == [.markRead, .duplicate, .archive, .delete])
        #expect(SessionAction.available(for: session("a")) == [.duplicate, .archive, .delete])
        var working = session("a")
        working.state = .working
        #expect(SessionAction.available(for: working) == [.complete, .duplicate, .archive, .delete])
        #expect(SessionAction.allCases.allSatisfy { !$0.title.isEmpty && !$0.symbol.rawValue.isEmpty })
    }

    @Test func swipesToTheActionsThatFitTheSidebar() {
        var working = session("a", unread: true)
        working.state = .working
        #expect(SessionAction.swiped(for: working) == [.markRead, .archive, .delete])
        #expect(SessionAction.swiped(for: session("a")) == [.archive, .delete])
    }

    @Test func asksBeforeDeletingOnly() {
        #expect(SessionAction.allCases.filter(\.isDestructive) == [.delete])
        #expect(SessionAction.allCases.filter { $0.confirmation != nil } == [.delete], "an archive is sent at once")
    }

    @Test func confirmsADeletionWithReturnAndCancelsItWithEscape() throws {
        let confirmation = try #require(SessionAction.delete.confirmation)
        #expect(confirmation.title == "Delete this session?")
        #expect(confirmation.message == "The conversation will be permanently deleted.")
        #expect(confirmation.confirm.title == SessionAction.delete.title)
        #expect(confirmation.confirm.style == .prominentDestructive, "filled in red")
        #expect(confirmation.confirm.shortcut == .defaultAction)
        #expect(confirmation.cancel?.shortcut == .cancelAction)
    }

    @Test func sendsTheCommandToTheService() async throws {
        let transport = FakeTransport()
        for path in ["read", "complete", "archive", "delete"] {
            transport.on("POST", "/v1/sessions/a/\(path)", answer: Hubloo_V1_ArchiveSessionResponse())
        }
        transport.on(
            "POST", "/v1/sessions/a/duplicate",
            answer: Hubloo_V1_DuplicateSessionResponse.with { $0.session = session("b") })
        let store = await Store.connected(machine: "m", transport: transport, sessions: [session("a")])

        for action in SessionAction.allCases {
            try await action.perform(on: "a", in: store)
        }

        #expect(
            transport.requests.map(\.path) == [
                "/v1/sessions/a/read", "/v1/sessions/a/complete", "/v1/sessions/a/duplicate", "/v1/sessions/a/archive",
                "/v1/sessions/a/delete",
            ])
        #expect(store.session("a")?.archived == false)
        await store.disconnect(machine: "m")
    }
}

@Suite struct SidebarSlideTests {
    @Test func aViewFurtherRightComesInFromTheTrailingEdge() {
        let slide = SidebarSlide.between(.folders, .recents)
        #expect(slide == .forward)
        #expect(slide.insertion == .trailing)
        #expect(slide.removal == .leading)
    }

    @Test func aViewFurtherLeftComesInFromTheLeadingEdge() {
        let slide = SidebarSlide.between(.recents, .folders)
        #expect(slide == .backward)
        #expect(slide.insertion == .leading)
        #expect(slide.removal == .trailing)
    }

    @Test func theDirectionFollowsThePlacesInTheSwitcherNotTheDistance() {
        #expect(SidebarSlide.between(.inProgress, .search) == .forward)
        #expect(SidebarSlide.between(.search, .inProgress) == .backward)
        #expect(SidebarSlide.between(.search, .recents) == .backward)
    }
}

@Suite struct SidebarHintTests {
    @Test func everyListInvitesToOpenAChatWithItsShortcut() {
        for mode in [SidebarMode.inProgress, .folders, .recents] {
            let hint = SidebarHint.hint(for: mode)
            #expect(hint?.shortcut == "⌘N")
            #expect(hint?.symbol == mode.symbol)
        }
    }

    @Test func theSearchSaysNothingUntilTypedThenThatItFoundNothing() {
        #expect(SidebarHint.hint(for: .search, query: " ") == nil, "the placeholder of the field invites to type")
        #expect(SidebarHint.hint(for: .search, query: "auth")?.message == "No results")
        #expect(SidebarHint.hint(for: .search, query: "auth")?.shortcut == nil)
    }

    @Test func aFailedSearchLeavesItsIconAlone() {
        #expect(SidebarHint.hint(for: .search, query: "auth", failed: true) == nil)
    }
}
