import AppKit
import ScreenCaptureKit
import ServiceSetup
import UniformTypeIdentifiers

/// ScratchWindow keeps the windows of a scratch instance on the display the harness named, a virtual
/// display nobody sees, and never brings the app to the front, which a scratch instance never does.
///
/// macOS opens a window on the display of the user, and SwiftUI may show the main window there as the
/// app launches: so each window of its own, titled and neither a sheet nor a child, moves to the
/// display as it is about to show, before AppKit orders it in (ScratchWindow.guardOrdering), and is
/// not ordered in at all while the display is not listed. The main window, which SwiftUI may leave
/// out, shows there once placed.
@MainActor
final class ScratchWindow {
    /// The keeper of the windows of the process, while one keeps them.
    private(set) static var current: ScratchWindow?
    /// Whether the ordering methods of NSWindow gave way to those of a scratch instance: exchanged
    /// twice, they would be AppKit's again.
    private static var isGuarding = false
    /// The window that says it is key, for the time of a click ScratchPointer sends it.
    static weak var keyWindow: NSWindow?

    private let displayID: CGDirectDisplayID
    private var watching: Task<Void, Never>?

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
    }

    /// Keeps the windows from now on: called as the launch begins, before any window shows.
    func start() {
        Self.current = self
        Self.guardOrdering()
        watching = Task { [weak self] in
            while !Task.isCancelled {
                self?.showMainWindow()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// The screen of the display, once AppKit lists it.
    private var screen: NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
    }

    /// Moves a window of its own to the display, unless it stands there already, and tells whether it
    /// may show: the main window fills the display under its menu bar, any other keeps its size,
    /// centred on it (ScratchInstance.frame). Sheets, child windows, panels without a title, menus
    /// and popovers go where their window goes. A window of its own may not show while the display
    /// is not listed: it would show on a display of the user.
    fileprivate func place(_ window: NSWindow) -> Bool {
        guard window.styleMask.contains(.titled), window.parent == nil, window.sheetParent == nil else {
            return true
        }
        guard let screen else { return false }
        guard window.screen != screen else { return true }
        let isMain = window.identifier?.rawValue.hasPrefix(HomeView.windowID) == true
        window.setFrame(
            ScratchInstance.frame(of: window.frame, isMain: isMain, on: screen.visibleFrame), display: false)
        return true
    }

    /// Shows the main window on the display, if SwiftUI left it out.
    private func showMainWindow() {
        for window in NSApp.windows where window.identifier?.rawValue.hasPrefix(HomeView.windowID) == true {
            if !window.isVisible, place(window), window.screen == screen { window.orderFrontRegardless() }
        }
    }

    /// Has every window of the process pass by place before AppKit orders it in, however it is asked
    /// to: the ordering methods of NSWindow give way to those of a scratch instance, which place the
    /// window, then call them.
    private static func guardOrdering() {
        guard !isGuarding else { return }
        isGuarding = true
        let pairs: [(Selector, Selector)] = [
            (#selector(NSWindow.order(_:relativeTo:)), #selector(NSWindow.scratchOrder(_:relativeTo:))),
            (#selector(NSWindow.orderFront(_:)), #selector(NSWindow.scratchOrderFront(_:))),
            (#selector(NSWindow.orderFrontRegardless), #selector(NSWindow.scratchOrderFrontRegardless)),
            (#selector(NSWindow.makeKeyAndOrderFront(_:)), #selector(NSWindow.scratchMakeKeyAndOrderFront(_:))),
            (#selector(getter: NSWindow.isKeyWindow), #selector(getter: NSWindow.scratchIsKeyWindow)),
        ]
        for (original, guarded) in pairs {
            guard let original = class_getInstanceMethod(NSWindow.self, original),
                let guarded = class_getInstanceMethod(NSWindow.self, guarded)
            else { continue }
            method_exchangeImplementations(original, guarded)
        }
    }
}

/// The ordering methods of a scratch instance, which ScratchWindow puts in the place of those of
/// AppKit: the window moves to the display of the harness, then AppKit orders it as asked. The
/// implementations are exchanged, so each calls the one of AppKit under its own name.
extension NSWindow {
    @objc fileprivate func scratchOrder(_ place: NSWindow.OrderingMode, relativeTo other: Int) {
        guard place == .out || mayShow else { return }
        scratchOrder(place, relativeTo: other)
    }

    @objc fileprivate func scratchOrderFront(_ sender: Any?) {
        guard mayShow else { return }
        scratchOrderFront(sender)
    }

    @objc fileprivate func scratchOrderFrontRegardless() {
        guard mayShow else { return }
        scratchOrderFrontRegardless()
    }

    @objc fileprivate func scratchMakeKeyAndOrderFront(_ sender: Any?) {
        guard mayShow else { return }
        scratchMakeKeyAndOrderFront(sender)
    }

    @objc fileprivate var scratchIsKeyWindow: Bool {
        ScratchWindow.keyWindow === self || scratchIsKeyWindow
    }

    /// Whether the window may show, once placed on the display of the harness.
    private var mayShow: Bool {
        ScratchWindow.current?.place(self) ?? true
    }
}

/// ScratchCapture captures the windows of the app, which needs no permission of the user.
@MainActor
enum ScratchCapture {
    /// The windows of the app, as a PNG.
    static func png() async throws -> Data {
        let image = try await windowsImage()
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ScratchError("cannot encode the capture") }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ScratchError("cannot encode the capture") }
        return data as Data
    }

    /// The windows of the app on the display of its largest one, menus and popovers included,
    /// cropped to its windows of the normal level, at the pixels of that display. Nothing else of the
    /// display shows: neither its menu bar nor its desktop, which the content of the process lists
    /// too.
    private static func windowsImage() async throws -> CGImage {
        let content = try await SCShareableContent.currentProcess
        let pid = ProcessInfo.processInfo.processIdentifier
        let shown = content.windows.filter {
            $0.owningApplication?.processID == pid && $0.isOnScreen && $0.frame.width > 1 && $0.frame.height > 1
        }
        guard let main = shown.max(by: { $0.frame.area < $1.frame.area }),
            let display = content.displays.first(where: { $0.frame.intersects(main.frame) })
        else { throw ScratchError("the app shows no window") }
        let windows = shown.filter { $0.frame.intersects(display.frame) }
        let union = windows.filter { $0.windowLayer == 0 }.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            .intersection(display.frame)
        let filter = SCContentFilter(display: display, including: windows)
        filter.includeMenuBar = false
        let scale = CGFloat(filter.pointPixelScale)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = union.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        configuration.width = Int(union.width * scale)
        configuration.height = Int(union.height * scale)
        configuration.showsCursor = false
        configuration.captureResolution = .best
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            let frames = content.windows.map { "\($0.windowID)/\($0.windowLayer)/\($0.isOnScreen):\($0.frame)" }
                .joined(separator: ", ")
            throw ScratchError("\(error) capturing \(union) of \(display.frame) at \(scale), windows \(frames)")
        }
    }
}

/// ScratchOutbox writes the files the harness asks for in the outbox of the instance alone: a file
/// right in it, by a plain name, never through a link. A file appears whole or not at all, written
/// beside its name, then renamed over it: the harness waits for it.
enum ScratchOutbox {
    static func write(_ data: Data, to path: String, of instance: ScratchInstance) throws {
        guard let url = instance.outboxFile(path) else { throw ScratchError("\(path) is not in the outbox of the run") }
        var info = stat()
        guard lstat(instance.outbox, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw ScratchError("the outbox of the run is not a folder")
        }
        let target = url.path(percentEncoded: false)
        if lstat(target, &info) == 0, info.st_mode & S_IFMT == S_IFLNK {
            throw ScratchError("\(path) is a link")
        }
        let partial = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).partial")
            .path(percentEncoded: false)
        unlink(partial)
        // Created anew, never through a link that would stand at its name.
        try data.write(to: URL(filePath: partial), options: .withoutOverwriting)
        guard rename(partial, target) == 0 else {
            unlink(partial)
            throw ScratchError("cannot write \(path)")
        }
    }
}

/// ScratchKey holds the keys the harness presses: their code and the characters they type.
enum ScratchKey {
    static let named: [String: (code: UInt16, characters: String)] = {
        var keys: [String: (code: UInt16, characters: String)] = [
            "return": (0x24, "\r"), "tab": (0x30, "\t"), "space": (0x31, " "), "delete": (0x33, "\u{7F}"),
            "escape": (0x35, "\u{1B}"), "left": (0x7B, "\u{F702}"), "right": (0x7C, "\u{F703}"),
            "down": (0x7D, "\u{F701}"), "up": (0x7E, "\u{F700}"), "pageup": (0x74, "\u{F72C}"),
            "pagedown": (0x79, "\u{F72D}"), "home": (0x73, "\u{F729}"), "end": (0x77, "\u{F72B}"),
            // The sign that opens the "@" list of the composer: Shift and 2 on a US keyboard, the event
            // carrying the sign itself.
            "@": (0x13, "@"),
        ]
        let letters: [(String, UInt16)] = [
            ("a", 0x00), ("s", 0x01), ("d", 0x02), ("f", 0x03), ("h", 0x04), ("g", 0x05), ("z", 0x06), ("x", 0x07),
            ("c", 0x08), ("v", 0x09), ("b", 0x0B), ("q", 0x0C), ("w", 0x0D), ("e", 0x0E), ("r", 0x0F), ("y", 0x10),
            ("t", 0x11), ("1", 0x12), ("2", 0x13), ("3", 0x14), ("4", 0x15), ("6", 0x16), ("5", 0x17), ("=", 0x18),
            ("9", 0x19), ("7", 0x1A), ("-", 0x1B), ("8", 0x1C), ("0", 0x1D), ("o", 0x1F), ("u", 0x20), ("i", 0x22),
            ("p", 0x23), ("l", 0x25), ("j", 0x26), ("k", 0x28), ("n", 0x2D), ("m", 0x2E), (",", 0x2B), (".", 0x2F),
            ("/", 0x2C),
        ]
        for (name, code) in letters { keys[name] = (code, name) }
        return keys
    }()
}

/// ScratchError is a failure the harness reads in words.
struct ScratchError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

extension NSView {
    /// The views under this one, at any depth, of type.
    func descendants<View: NSView>(of type: View.Type) -> [View] {
        subviews.flatMap { subview in
            let own: [View] = (subview as? View).map { [$0] } ?? []
            return own + subview.descendants(of: type)
        }
    }
}

extension CGRect {
    var area: CGFloat { width * height }
}
