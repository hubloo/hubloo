import AppKit
import Chat
import Composer
import DesignSystem
import FeatureCore
import Inspector
import Kit
import SwiftUI
import Testing

@testable import Shell

/// The field of the new session takes the focus whichever way the screen comes, and the composer
/// of a chat as a session opens, so the user types at once; among chats side by side, the composer
/// of the active one.
@MainActor @Suite struct FocusTests {
    @Test func theAppOpensOnTheNewSessionReadyToType() async throws {
        let app = FocusWindow(on: .newSession)
        try await app.settle { $0.focusedField != nil }
        #expect(app.fields.count == 1)
    }

    @Test func commandNAndThePlusLeaveAChatForTheFieldOfTheNewSession() async throws {
        let app = FocusWindow(on: .session("s1"))
        let composer = try await app.focused()
        app.navigation.startNewSession()
        try await app.settle { $0.focusedField.map { $0 !== composer } ?? false }
    }

    @Test func theLastSessionGoneLeavesTheFocusInTheField() async throws {
        let app = FocusWindow(on: .session("s1"), sessions: [PreviewFixtures.sessions()[0]])
        let composer = try await app.focused()
        app.navigation.leave("s1", session: app.store.session)
        #expect(app.navigation.selection == .newSession)
        try await app.settle { $0.focusedField.map { $0 !== composer } ?? false }
    }

    @Test func askingForTheNewSessionAgainGivesTheFocusBack() async throws {
        let app = FocusWindow(on: .newSession)
        let field = try await app.focused()
        app.window.makeFirstResponder(nil)
        app.navigation.startNewSession()
        try await app.settle { $0.focusedField === field }
    }

    @Test func theNewSessionThatFollowsTheOnboardingIsReadyToType() async throws {
        let app = FocusWindow(on: .newSession, onboarded: false)
        try app.settings.update { $0.profile.onboarded = true }
        try await app.settle { $0.focusedField != nil }
    }

    @Test func aSessionOpenedFromTheSidebarHasItsComposerReadyToType() async throws {
        let app = FocusWindow(on: .session("s1"))
        let composer = try await app.focused()
        app.navigation.open("s3")
        try await app.settle { $0.focusedField.map { $0 !== composer } ?? false }
    }

    @Test func aGroupOpensWithTheComposerOfItsActiveChatReadyToType() async throws {
        let app = FocusWindow(on: .session("s3"), groups: [ChatGroup(id: "g", sessionIDs: ["s1", "s3"])])
        try await app.settle { $0.fields.count == 2 && $0.focusedField != nil }
        #expect(app.focusedField === app.fields.last, "the chat on the right is active")
    }

    @Test func theKeysMoveTheFocusToTheChatTheyActivate() async throws {
        let app = FocusWindow(on: .session("s3"), groups: [ChatGroup(id: "g", sessionIDs: ["s1", "s3"])])
        try await app.settle { $0.fields.count == 2 && $0.focusedField != nil }
        let left = try #require(app.fields.first)
        app.navigation.activate("s1", focus: true)
        try await app.settle { $0.focusedField === left }
        #expect(app.navigation.selectedSessionID == "s1")
    }

    @Test func theFocusLandingInAChatMakesItActive() async throws {
        let app = FocusWindow(on: .session("s3"), groups: [ChatGroup(id: "g", sessionIDs: ["s1", "s3"])])
        try await app.settle { $0.fields.count == 2 && $0.focusedField != nil }
        let left = try #require(app.fields.first)
        app.window.makeFirstResponder(left)
        try await app.settle { $0.navigation.selectedSessionID == "s1" }
        #expect(app.navigation.shownSessionIDs == ["s1", "s3"])
    }

    @Test func theFocusReachingTheConversationOfAChatMakesItActive() async throws {
        let app = FocusWindow(on: .session("s3"), groups: [ChatGroup(id: "g", sessionIDs: ["s1", "s3"])])
        try await app.settle { $0.fields.count == 2 && $0.conversations.count == 2 }
        let left = try #require(app.conversations.first)
        app.window.makeFirstResponder(left)
        try await app.settle { $0.navigation.selectedSessionID == "s1" }
        #expect(app.window.firstResponder === left, "the focus stays in the conversation")
    }

    @Test func aChatBesideOpensReadyToTypeAndClosesBackToItsNeighbour() async throws {
        let app = FocusWindow(on: .session("s1"))
        let composer = try await app.focused()
        app.navigation.openDraft(machineID: nil, folder: nil)
        try await app.settle { $0.fields.count == 2 && $0.focusedField.map { $0 !== composer } ?? false }
        #expect(app.focusedField === app.fields.last, "the chat beside stands on the right")
        app.navigation.closeDraft()
        try await app.settle { $0.fields.count == 1 && $0.focusedField === composer }
    }

    @Test func commandDownInAChatBesideHoldingTextMovesItsCaret() async throws {
        let app = FocusWindow(on: .session("s1"))
        let composer = try await app.focused()
        app.navigation.openDraft(machineID: nil, folder: nil)
        try await app.settle { $0.fields.count == 2 && $0.focusedField.map { $0 !== composer } ?? false }
        let field = try #require(app.focusedField)
        field.insertText("Half a thought", replacementRange: NSRange(location: 0, length: 0))
        field.setSelectedRange(NSRange(location: 2, length: 0))

        SessionStep.run(.next, navigation: app.navigation, in: app.window)
        #expect(field.selectedRange() == NSRange(location: field.string.utf16.count, length: 0))
        SessionStep.run(.previous, navigation: app.navigation, in: app.window)
        #expect(field.selectedRange() == NSRange(location: 0, length: 0))
        #expect(app.navigation.selection == .session("s1"), "the sidebar does not step")
        #expect(app.navigation.draft != nil, "the chat beside stays, its text with it")
        #expect(field.string == "Half a thought")
    }

    @Test func commandDownInTheSearchHoldingTextMovesItsCaret() async throws {
        let app = FocusWindow(on: .session("s1"))
        _ = try await app.focused()
        app.navigation.focusSearch()
        try await app.settle { $0.searchField != nil }
        let search = try #require(app.searchField)
        if (app.window.firstResponder as? NSTextView)?.isFieldEditor != true { app.window.makeFirstResponder(search) }
        try await app.settle { ($0.window.firstResponder as? NSTextView)?.isFieldEditor == true }
        let field = try #require(app.window.firstResponder as? NSTextView)
        field.insertText("auth", replacementRange: NSRange(location: 0, length: 0))
        field.setSelectedRange(NSRange(location: 0, length: 0))

        SessionStep.run(.next, navigation: app.navigation, in: app.window)
        #expect(field.selectedRange() == NSRange(location: 4, length: 0))
        #expect(app.navigation.selection == .session("s1"))
    }

    @Test func commandDownInAnEmptyTextStepsThroughTheSidebar() async throws {
        let app = FocusWindow(on: .session("s1"))
        _ = try await app.focused()
        try await app.settle { $0.navigation.visibleSessionIDs.count > 1 }
        let direction: Navigation.Direction = app.navigation.visibleSessionIDs.last == "s1" ? .previous : .next
        SessionStep.run(direction, navigation: app.navigation, in: app.window)
        #expect(app.navigation.selection != .session("s1"), "an empty composer has nowhere to move")
    }

    @Test func aChatBesideComesBackWithWhatWasWrittenInIt() async throws {
        let app = FocusWindow(on: .session("s1"))
        let composer = try await app.focused()
        app.navigation.openDraft(machineID: nil, folder: nil)
        try await app.settle { $0.fields.count == 2 && $0.focusedField.map { $0 !== composer } ?? false }
        try #require(app.focusedField).insertText("Half a thought", replacementRange: NSRange(location: 0, length: 0))
        try await app.settle { $0.navigation.draftTexts["s1"] == "Half a thought" }

        app.navigation.open("s3")
        try await app.settle { $0.fields.count == 1 }
        app.navigation.open("s1")
        try await app.settle { $0.fields.count == 2 }
        try await app.settle { $0.fields.last?.string == "Half a thought" }
    }

    @Test func aChatLeavingItsGroupGivesTheFocusToItsNeighbour() async throws {
        let app = FocusWindow(
            on: .session("s2"), groups: [ChatGroup(id: "g", sessionIDs: ["s1", "s2", "s3"])])
        try await app.settle { $0.fields.count == 3 && $0.focusedField != nil }
        let left = try #require(app.fields.first)
        app.navigation.leaveGroup("s2")
        try await app.settle { $0.fields.count == 2 && $0.focusedField === left }
        #expect(app.navigation.shownSessionIDs == ["s1", "s3"])
    }
}

/// FocusWindow hosts the main window in a window off every screen, never ordered in.
@MainActor private final class FocusWindow {
    let window: NSWindow
    let navigation: Navigation
    let settings: SettingsModel
    let store: Store
    private let host: NSView

    init(
        on selection: Navigation.Selection, sessions: [Hubloo_V1_Session]? = nil, onboarded: Bool = true,
        groups: [ChatGroup] = []
    ) {
        window = NSWindow(
            contentRect: CGRect(x: -20_000, y: -20_000, width: 1200, height: 800),
            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        navigation = Navigation(selection: selection, groups: ChatGroups(groups))
        settings = PreviewFixtures.settingsModel(firstName: onboarded ? "Maxime" : "")
        let store = Store(
            snapshot: StoreSnapshot(
                machines: [PreviewFixtures.machineID: .init(sessions: sessions ?? PreviewFixtures.sessions())]))
        self.store = store
        let root = HublooWindow(secrets: InMemorySecretStore()) { id in
            ChatScreen(sessionID: id, store: store)
        } inspector: { id in
            InspectorScreen(sessionID: id, store: store)
        }
        .previewEnvironment(.light, store: store, settings: settings, navigation: navigation)
        host = NSHostingView(rootView: root)
        window.contentView = host
    }

    /// The text of every composer in the window, from left to right.
    var fields: [InputTextView] {
        func find(_ view: NSView) -> [InputTextView] {
            (view as? InputTextView).map { [$0] } ?? view.subviews.flatMap(find)
        }
        return find(host).sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// The conversation of every chat in the window, from left to right.
    var conversations: [NSView] {
        func find(_ view: NSView) -> [NSView] {
            let found = String(describing: type(of: view)) == "TranscriptDocument" ? [view] : []
            return found + view.subviews.flatMap(find)
        }
        return find(host).sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// The field of the search of the sidebar, once it shows: the text field on the left.
    var searchField: NSTextField? {
        func find(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap(find)
        }
        return find(host).first { $0.convert($0.bounds, to: nil).maxX < ColumnLayout.sidebarDefault }
    }

    /// The text of a composer that holds the focus of the window.
    var focusedField: InputTextView? {
        window.firstResponder as? InputTextView
    }

    /// Waits for a text of a composer to take the focus, and returns it.
    func focused() async throws -> InputTextView {
        try await settle { $0.focusedField != nil }
        return try #require(focusedField)
    }

    /// Lays the window out, the tasks of the main actor running between the passes as in the app,
    /// until done says so, up to a deadline.
    func settle(until done: (FocusWindow) -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        } while !done(self) && ContinuousClock.now < deadline
        try #require(done(self))
    }
}
