#if os(macOS)
    import AppKit
    import ObjectiveC
    import SwiftUI
    import Testing

    @testable import DesignSystem

    /// The keys a confirmation takes, sent to the window of its sheet as AppKit sends them: the
    /// windows say they are shown and key, and none is ever ordered in.
    @MainActor @Suite(.serialized) struct ConfirmationKeysTests {
        private let delete = Confirmation(
            "Delete this session?", message: "The conversation will be permanently deleted.", action: "Delete",
            isDestructive: true)

        @Test func returnPressesADestructiveAction() {
            #expect(press(.return, on: delete) == [.confirm])
        }

        @Test func escapeCancels() {
            #expect(press(.escape, on: delete) == [.cancel])
        }

        @Test func returnPressesAnActionThatCanBeUndone() {
            #expect(press(.return, on: Confirmation("Push the branch?", action: "Push")) == [.confirm])
        }

        @Test func returnAndEscapeDismissAnAlert() {
            let alert = Confirmation.alert("The service refused the action")
            #expect(press(.return, on: alert) == [.confirm])
            #expect(press(.escape, on: alert) == [.cancel])
        }

        @Test func theSheetOfTheModifierRunsTheActionOnReturn() {
            let probe = SheetProbe()

            let presented = probe.present(delete, thenPress: .return)

            #expect(presented, "the sheet is presented")
            #expect(probe.performed == ["s1"])
            #expect(probe.subject == nil, "the sheet closes")
        }

        @Test func theSheetOfTheModifierCancelsOnEscape() {
            let probe = SheetProbe()

            let presented = probe.present(delete, thenPress: .escape)

            #expect(presented, "the sheet is presented")
            #expect(probe.performed.isEmpty)
            #expect(probe.subject == nil, "the sheet closes")
        }

        /// press sends key to a sheet of confirmation and returns the buttons it pressed.
        private func press(_ key: Key, on confirmation: DesignSystem.Confirmation) -> [Pressed] {
            var pressed: [Pressed] = []
            let window = KeyWindow()
            let hosting = NSHostingView(
                rootView: ConfirmationSheet(
                    confirmation: confirmation, onConfirm: { pressed.append(.confirm) },
                    onCancel: { pressed.append(.cancel) }))
            window.contentView = hosting
            settle(hosting)
            send(key, to: window)
            return pressed
        }
    }

    /// Pressed is a button of a confirmation.
    private enum Pressed {
        case confirm
        case cancel
    }

    /// Key is a key sent to a window.
    private enum Key {
        case `return`
        case escape

        var characters: String { self == .return ? "\r" : "\u{1b}" }
        var code: UInt16 { self == .return ? 36 : 53 }
    }

    /// send sends key to window, as AppKit does: first as a key equivalent, then to the window.
    @MainActor private func send(_ key: Key, to window: NSWindow) {
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false,
            keyCode: key.code)
        guard let event, !window.performKeyEquivalent(with: event) else { return }
        window.keyDown(with: event)
    }

    /// settle lets SwiftUI lay out hosting and bind the keys of its buttons.
    @MainActor private func settle(_ hosting: NSView) {
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// KeyWindow says it is shown and key, so its views take the keys sent to it; it is never
    /// ordered in.
    private final class KeyWindow: NSWindow {
        init() {
            super.init(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered,
                defer: true)
            isReleasedWhenClosed = false
        }

        override var isVisible: Bool { true }
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    /// SheetProbe presents the sheet of the confirmation modifier in a window never ordered in,
    /// catching the sheet AppKit would begin, which never shows either.
    @MainActor private final class SheetProbe {
        private(set) var performed: [String] = []
        var subject: String? = "s1"

        /// present presents confirmation over a window, sends key to the window of its sheet, and
        /// tells whether the sheet was presented.
        func present(_ confirmation: DesignSystem.Confirmation, thenPress key: Key) -> Bool {
            let window = KeyWindow()
            let binding = Binding(get: { self.subject }, set: { self.subject = $0 })
            let hosting = NSHostingView(
                rootView: Color.clear.frame(width: 400, height: 300)
                    .confirmation(confirmation, subject: binding) { self.performed.append($0) })
            window.contentView = hosting
            return SheetCatcher.catching {
                for _ in 0..<40 where SheetCatcher.sheets.isEmpty {
                    settle(hosting)
                }
                guard let sheet = SheetCatcher.sheets.last, let content = sheet.contentView else { return false }
                settle(content)
                send(key, to: sheet)
                settle(hosting)
                return true
            }
        }
    }

    /// SheetCatcher replaces, while it catches, what would order a window in or begin a sheet: a
    /// sheet begun is kept rather than shown, and no window reaches the screen.
    @MainActor private enum SheetCatcher {
        static var sheets: [NSWindow] = []

        static func catching<T>(_ body: () -> T) -> T {
            sheets = []
            let order = replace(
                NSWindow.self, #selector(NSWindow.order(_:relativeTo:)),
                with: { (_: NSWindow, _: Int, _: Int) in } as @convention(block) (NSWindow, Int, Int) -> Void)
            let begin = replace(
                NSWindow.self, #selector(NSWindow.beginSheet(_:completionHandler:)),
                with: { (_: NSWindow, sheet: NSWindow, _: AnyObject?) in
                    MainActor.assumeIsolated { sheets.append(sheet) }
                } as @convention(block) (NSWindow, NSWindow, AnyObject?) -> Void)
            let end = replace(
                NSWindow.self, #selector(NSWindow.endSheet(_:returnCode:)),
                with: { (_: NSWindow, _: NSWindow, _: Int) in } as @convention(block) (NSWindow, NSWindow, Int) -> Void)
            let endPlain = replace(
                NSWindow.self, #selector(NSWindow.endSheet(_:)),
                with: { (_: NSWindow, _: NSWindow) in } as @convention(block) (NSWindow, NSWindow) -> Void)
            defer {
                restore(endPlain)
                restore(end)
                restore(begin)
                restore(order)
            }
            return body()
        }

        private static func replace<Block>(_ cls: AnyClass, _ selector: Selector, with block: Block) -> (Method, IMP)? {
            guard let method = class_getInstanceMethod(cls, selector) else { return nil }
            return (method, method_setImplementation(method, imp_implementationWithBlock(block)))
        }

        private static func restore(_ replaced: (Method, IMP)?) {
            guard let (method, original) = replaced else { return }
            method_setImplementation(method, original)
        }
    }
#endif
