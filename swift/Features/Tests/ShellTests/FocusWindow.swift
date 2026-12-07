import AppKit
import Chat
import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Inspector
import Kit
import SwiftUI
import Testing

@testable import Shell

/// FocusWindow hosts the main window in a window off every screen, never ordered in; isKey makes
/// the window say it takes the keys, as the window of the app in front does.
@MainActor final class FocusWindow {
    let window: NSWindow
    let navigation: Navigation
    let settings: SettingsModel
    let store: Store
    private let host: NSView

    init(
        on selection: Navigation.Selection, sessions: [Hubloo_V1_Session]? = nil, onboarded: Bool = true,
        groups: [ChatGroup] = [], isKey: Bool = false
    ) {
        window = (isKey ? KeyWindow.self : NSWindow.self).init(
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
        if isKey { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window) }
    }

    /// Tells the window takes the keys again, as AppKit does as the user comes back to it from
    /// another window or app.
    func takeKeys() {
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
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

    /// The views that follow the presses in each chat, from left to right.
    var activations: [ChatActivation.WatcherView] {
        func find(_ view: NSView) -> [ChatActivation.WatcherView] {
            (view as? ChatActivation.WatcherView).map { [$0] } ?? view.subviews.flatMap(find)
        }
        return find(host).sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
    }

    /// A press of the primary button in the middle of view, as the window delivers it.
    func press(in view: NSView) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// Runs the main run loop until what the presses taken so far left for once a view had them
    /// ran: it runs in order, before what is left after it.
    func finishPresses() {
        let finished = Flag()
        RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated { finished.isSet = true } }
        runMainLoop { finished.isSet }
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

    /// Whether the caret is in the field of the search: the field editor of the window edits it.
    var searchHasFocus: Bool {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, let searchField else {
            return false
        }
        return editor.delegate as? NSTextField === searchField
    }

    /// Lays the window out a few more passes, the tasks of the main actor running between them, and
    /// checks that kept stays true all along.
    func holds(_ kept: (FocusWindow) -> Bool) async throws {
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
            try #require(kept(self))
        }
    }

    /// Waits for a text of a composer to take the focus, and returns it.
    func focused() async throws -> InputTextView {
        try await settle { $0.focusedField != nil }
        return try #require(focusedField)
    }

    /// Lays the window out, the tasks of the main actor running between the passes as in the app,
    /// until done says so. done is read only after a first pass, so a change the test just made
    /// lands before it.
    func settle(until done: (FocusWindow) -> Bool) async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
        await eventually("the window to settle") {
            if done(self) { return true }
            host.layoutSubtreeIfNeeded()
            return false
        }
        try #require(done(self))
    }
}

/// KeyWindow is a window that says it takes the keys, as the window of the app in front does,
/// without ever being ordered in.
private final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var canBecomeKey: Bool { true }
}

/// Flag is set once what a test waits for ran.
@MainActor private final class Flag {
    var isSet = false
}
