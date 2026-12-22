import AppKit
import DesignSystem
import FeatureCore
import Notifications
import ScreenCaptureKit
import ServiceSetup

/// ScratchControl runs the commands of the visual harness in a scratch instance
/// (scripts/visual-harness.sh): the distributed notification `com.hubloo.app.scratch.command`, whose
/// object is the socket the instance follows, carries a `command`, its `arguments` and the `reply`
/// file the answer goes to, `ok` or `error` on its first line, then what the command prints.
///
/// The commands act from inside the app, on the elements its views give to accessibility and on the
/// events of its window: a window that never comes to the front answers the accessibility of other
/// processes with the application alone, and the app captures its own windows without the permission
/// to record the screen that a capture from outside needs.
@MainActor
final class ScratchControl: NSObject {
    static let request = Notification.Name("com.hubloo.app.scratch.command")

    private let instance: ScratchInstance
    private let services: AppServices

    init(instance: ScratchInstance, services: AppServices) {
        self.instance = instance
        self.services = services
    }

    /// Answers the harness from now on.
    func start() {
        // The app is never active: the commands must not wait for it to be.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(requested(_:)), name: Self.request, object: instance.socketPath,
            suspensionBehavior: .deliverImmediately)
        // ScreenCaptureKit takes a while the first time a process asks it: the first capture does not.
        Task { _ = try? await SCShareableContent.currentProcess }
    }

    @objc private func requested(_ notification: Notification) {
        // The answer goes to the outbox of the run, or nowhere.
        guard let info = notification.userInfo, let command = info["command"] as? String,
            let reply = info["reply"] as? String, instance.outboxFile(reply) != nil
        else { return }
        let arguments = info["arguments"] as? [String] ?? []
        Task {
            let answer: String
            do {
                answer = "ok\n" + (try await run(command, arguments))
            } catch {
                answer = "error\n\(error)"
            }
            try? ScratchOutbox.write(Data(answer.utf8), to: reply, of: instance)
        }
    }

    /// What a command does with its arguments, and what it prints.
    private typealias Command = @MainActor (ScratchControl, [String]) async throws -> String

    /// The commands, by name.
    private static let commands: [String: Command] = [
        "capture": { control, arguments in
            try ScratchOutbox.write(
                try await ScratchCapture.png(), to: try argument(0, of: arguments), of: control.instance)
            return ""
        },
        "open-session": { control, arguments in
            try await control.open(try argument(0, of: arguments))
            return ""
        },
        "dump": { control, arguments in
            try ScratchElement.dump(of: control.frontWindow(), depth: arguments.first.flatMap(Int.init) ?? 60)
        },
        "press": { control, arguments in
            try ScratchElement.press(try argument(0, of: arguments), in: control.frontWindow())
            return ""
        },
        "set-value": { control, arguments in
            try ScratchElement.setValue(
                try argument(1, of: arguments), of: try argument(0, of: arguments), in: control.frontWindow())
            return ""
        },
        "scroll": { control, arguments in
            guard let position = Double(try argument(0, of: arguments)), (0...1).contains(position) else {
                throw ScratchError("the position is a number from 0 to 1")
            }
            try control.scroll(to: position)
            return ""
        },
        "wheel": { control, arguments in
            guard let lines = Int(try argument(0, of: arguments)) else { throw ScratchError("the lines are a number") }
            try await control.wheel(lines: lines, steps: arguments.dropFirst().first.flatMap(Int.init) ?? 10)
            return ""
        },
        "send": { control, arguments in
            try control.send(try argument(0, of: arguments))
            return ""
        },
        "key": { control, arguments in
            try control.key(try argument(0, of: arguments))
            return ""
        },
        "zoom": { control, arguments in
            try control.zoom(try argument(0, of: arguments))
            return ""
        },
        "toggle-detail": { control, arguments in
            guard let number = Int(arguments.first ?? "1"), number > 0 else {
                throw ScratchError("the line is a number from 1")
            }
            try control.toggleDetail(number)
            return ""
        },
        "click": { control, arguments in
            guard let left = Double(try argument(0, of: arguments)), let top = Double(try argument(1, of: arguments))
            else {
                throw ScratchError("the point is two numbers of points, from the top left corner of the window")
            }
            try ScratchPointer.click(at: CGPoint(x: left, y: top), in: control.frontWindow())
            return ""
        },
        "drag": { try ScratchDrag.drag($1, in: $0.mainWindow(), drop: false) },
        "drop": { try ScratchDrag.drag($1, in: $0.mainWindow(), drop: true) },
        "later": { control, _ in try await ScratchImportOffer.later(of: control.services, in: control.instance) },
        "hits": { control, _ in
            try ScratchPointer.hits(in: control.mainWindow(), conversation: control.conversation())
        },
        "resize": { control, arguments in
            guard let width = Double(try argument(0, of: arguments)),
                let height = Double(try argument(1, of: arguments))
            else { throw ScratchError("the size is two numbers of points") }
            try control.resize(width: width, height: height)
            return ""
        },
    ]

    private func run(_ command: String, _ arguments: [String]) async throws -> String {
        if try await ScratchTasks.run(command, arguments, of: services, in: frontWindow) { return "" }
        guard let run = Self.commands[command] else { throw ScratchError("unknown command \(command)") }
        return try await run(self, arguments)
    }

    private static func argument(_ index: Int, of arguments: [String]) throws -> String {
        guard index < arguments.count else { throw ScratchError("missing argument \(index + 1)") }
        return arguments[index]
    }

    private func resize(width: Double, height: Double) throws {
        let window = try mainWindow()
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size = CGSize(width: width, height: height)
        window.setFrame(frame, display: true)
    }

    /// The window dump, press, set-value, click and key act on: the sheet open on the window in front
    /// of the app, or that window, the settings once cmd+, opened them, the main window otherwise.
    private func frontWindow() throws -> NSWindow {
        let front = NSApp.orderedWindows.first {
            $0.isVisible && $0.styleMask.contains(.titled) && $0.sheetParent == nil && !($0 is NSPanel)
        }
        let window = try front ?? mainWindow()
        return window.attachedSheet ?? window
    }

    private func mainWindow() throws -> NSWindow {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(HomeView.windowID) == true })
        else { throw ScratchError("the app shows no window") }
        return window
    }

    /// Opens the session as a link of a notification does, then waits until the window shows it.
    private func open(_ sessionID: String) async throws {
        guard let link = SessionLink.url(for: sessionID) else { throw ScratchError("no link for \(sessionID)") }
        services.open(link)
        for _ in 0..<100 where !services.navigation.shownSessionIDs.contains(sessionID) {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard services.navigation.shownSessionIDs.contains(sessionID) else {
            throw ScratchError("the window does not show \(sessionID)")
        }
    }

    /// The scroll view of the conversation: the tallest that scrolls vertically, the largest of them.
    private func conversation() throws -> NSScrollView {
        let window = try mainWindow()
        guard let content = window.contentView else { throw ScratchError("the window has no content") }
        let scrollViews = content.descendants(of: NSScrollView.self).filter {
            $0.hasVerticalScroller && !$0.isHiddenOrHasHiddenAncestor && $0.visibleRect.width > 0
        }
        guard let largest = scrollViews.max(by: { $0.visibleRect.area < $1.visibleRect.area }) else {
            throw ScratchError("the window has no scroll view")
        }
        return largest
    }

    /// Scrolls the conversation to position, 0 its top and 1 its bottom, as dragging its scroller
    /// does: within a live scroll, which the conversation takes for a move of the reader rather than
    /// one it undoes to follow its bottom.
    private func scroll(to position: Double) throws {
        let scrollView = try conversation()
        guard let document = scrollView.documentView else { throw ScratchError("the scroll view is empty") }
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let top = -insets.top
        let bottom = max(top, document.frame.height + insets.bottom - clip.bounds.height)
        let offset = document.isFlipped ? top + (bottom - top) * position : top + (bottom - top) * (1 - position)
        let center = NotificationCenter.default
        center.post(name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: offset))
        scrollView.reflectScrolledClipView(clip)
        center.post(name: NSScrollView.didLiveScrollNotification, object: scrollView)
        center.post(name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
    }

    /// Opens or closes the details of the n-th line of the conversation in view that has some, from
    /// the top, as a click on it does.
    private func toggleDetail(_ number: Int) throws {
        let scrollView = try conversation()
        guard let document = scrollView.documentView else { throw ScratchError("the scroll view is empty") }
        let visible = document.visibleRect
        let canvases = document.descendants(of: RowCanvas.self)
            .filter { !$0.isHiddenOrHasHiddenAncestor && document.convert($0.bounds, from: $0).intersects(visible) }
            .sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
        let toggles = canvases.flatMap { canvas in
            (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSObject }.filter(ScratchElement.isToggle)
        }
        guard toggles.indices.contains(number - 1) else {
            throw ScratchError("\(toggles.count) lines with details in view, no \(number)")
        }
        try ScratchElement.press(toggles[number - 1])
    }

    /// Scrolls the conversation by lines with the events of a wheel, a frame apart: positive goes up,
    /// towards the top.
    private func wheel(lines: Int, steps: Int) async throws {
        let scrollView = try conversation()
        let steps = max(1, steps)
        let perStep = Int32(max(1, abs(lines) / steps)) * (lines < 0 ? -1 : 1)
        for _ in 0..<steps {
            guard
                let cgEvent = CGEvent(
                    scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: perStep, wheel2: 0, wheel3: 0),
                let event = NSEvent(cgEvent: cgEvent)
            else { throw ScratchError("could not make a scroll event") }
            scrollView.scrollWheel(with: event)
            try await Task.sleep(for: .milliseconds(16))
        }
    }

    /// Types text in the composer of the active chat, then sends it as Return does.
    private func send(_ text: String) throws {
        let window = try mainWindow()
        guard let content = window.contentView,
            let input = content.descendants(of: InputTextView.self).first(where: {
                $0.isEditable && !$0.isHiddenOrHasHiddenAncestor
            })
        else { throw ScratchError("the window shows no composer") }
        window.makeFirstResponder(input)
        input.insertText(text, replacementRange: input.selectedRange())
        input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Sends the keys of combo, such as cmd+f or escape, to the window in front, as the keyboard does.
    private func key(_ combo: String) throws {
        let window = try frontWindow()
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard let name = parts.last, let key = ScratchKey.named[name] else {
            throw ScratchError("unknown key \(combo)")
        }
        var flags: NSEvent.ModifierFlags = []
        for modifier in parts.dropLast() {
            switch modifier {
            case "cmd": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "alt", "option": flags.insert(.option)
            case "ctrl": flags.insert(.control)
            default: throw ScratchError("unknown modifier \(modifier)")
            }
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: key.characters,
                    charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code)
            else { throw ScratchError("could not make a key event") }
            if type == .keyDown, !flags.isEmpty, NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
                return
            }
            window.sendEvent(event)
        }
    }

    /// Zooms the interface as the items of the View menu do.
    private func zoom(_ step: String) throws {
        let shortcut: AppShortcut
        switch step {
        case "in": shortcut = .zoomIn
        case "out": shortcut = .zoomOut
        case "reset": shortcut = .actualSize
        default: throw ScratchError("zoom in, out or reset")
        }
        guard let command = services.zoom.command(for: shortcut) else { throw ScratchError("the zoom is at its limit") }
        command()
    }
}
