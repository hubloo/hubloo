import AppKit
import DesignSystem
import FeatureCore
import FeatureTesting
import Kit
import SwiftUI
import Testing

@testable import Tasks

/// TaskScreen is the centre of the window on the space spc_1, in a window off every screen, never
/// ordered in, which says it takes the keys as the window in front does.
@MainActor final class TaskScreen {
    let transport = FakeTransport()
    let store: Store
    let navigation = Navigation()
    let keyValues = MemoryKeyValueStore()
    let settings: SettingsModel
    let window: NSWindow
    let host: NSView

    var place: TaskNavigation { navigation.tasks }

    private final class KeyWindow: OffscreenWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    /// Shows tasks, those of spc_1, from spaceID; from no space when it is nil, as the app opens. content
    /// is what the window shows, the centre when it is nil.
    init(
        _ tasks: [Hubloo_V1_Task], in spaceID: String? = "spc_1", size: CGSize = CGSize(width: 900, height: 700),
        content: AnyView? = nil
    ) async {
        let space = Hubloo_V1_Space.with {
            $0.id = "spc_1"
            $0.name = "Home"
            $0.taskCount = Int32(tasks.count)
        }
        transport.on("GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [space] })
        transport.on("GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = tasks })
        for task in tasks {
            transport.on("GET", "/v1/tasks/\(task.id)", answer: Hubloo_V1_GetTaskResponse.with { $0.task = task })
        }
        let store = await Store.connected(machine: "mac", transport: transport)
        self.store = store
        store.followTasks(of: "mac")
        await eventually("the tasks") { store.tasks.tree(of: "spc_1") != nil }
        navigation.tasks.isShown = true
        if let spaceID { navigation.tasks.openSpace(spaceID) }
        settings = SettingsModel(store: KeyValueSettingsStore(store: keyValues))
        window = KeyWindow(size: size)
        host = NSHostingView(
            rootView: (content ?? AnyView(TasksView(secrets: InMemorySecretStore())))
                .animationsFollowing(settings)
                .previewEnvironment(.light, store: store, settings: settings, navigation: navigation))
        window.contentView = host
    }

    /// The page the window shows, once it is laid out, and the board in it, which scrolls sideways.
    var page: Page? { scrollView(in: host).map(Page.init) }
    var columns: NSScrollView? { page?.view.documentView.flatMap(scrollView) }

    private func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    /// Page is a page that scrolls down.
    @MainActor struct Page {
        let view: NSScrollView

        /// How far it scrolled, and how far it may.
        var offset: CGFloat { view.contentView.bounds.minY }
        var end: CGFloat { (view.documentView?.frame.height ?? 0) - view.contentView.bounds.height }
        /// Its top in the window, from the top of the window.
        var top: CGFloat { view.window.map { $0.frame.height - view.convert(view.bounds, to: nil).maxY } ?? 0 }
    }

    /// A drag of the card of a task over the window, which the pointer took from its board.
    func drag(_ id: String) -> FakeDrag {
        place.draggedTaskID = id
        return FakeDrag(id, type: TaskDrag.typeIdentifier, over: window)
    }

    /// The text being edited, while a field has the focus.
    var editor: NSTextView? { window.firstResponder as? NSTextView }

    /// The field that holds a text, with the focus or not.
    func field(_ text: String) -> NSTextField? {
        fields.first { $0.stringValue == text || $0.currentEditor()?.string == text }
    }

    /// The field that shows a placeholder.
    func field(placeholder: String) -> NSTextField? { fields.first { $0.placeholderString == placeholder } }

    /// Gives a field the focus, as a click in it does.
    func focus(_ field: NSTextField) { window.makeFirstResponder(field) }

    private var fields: [NSTextField] {
        func find(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(find)
        }
        return find(host)
    }

    /// Presses a key in the window, as the keyboard does: what the menus and the buttons take of it
    /// first, then the view with the focus.
    func press(_ characters: String, code: UInt16) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        window.sendEvent(event)
    }

    /// Lays the window out, the tasks of the main actor running between the passes as in the app,
    /// until done says so.
    func settle(until done: (TaskScreen) -> Bool) async throws {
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
