import AppKit
import ScreenCaptureKit
import ServiceSetup
import UniformTypeIdentifiers

/// ScratchWindow keeps the windows of a scratch instance on the display the harness named, a virtual
/// display nobody sees: each titled window the app opens moves there, filling the display under its
/// menu bar, and the main window shows there without the app ever coming to the front, which a
/// scratch instance never does.
@MainActor
final class ScratchWindow {
    private let displayID: CGDirectDisplayID
    private var placed: Set<ObjectIdentifier> = []
    private var watching: Task<Void, Never>?

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
    }

    /// Places the windows from now on: the app opens them as it goes, so they are looked at twice a
    /// second, a few windows each time.
    func start() {
        watching = Task { [weak self] in
            while !Task.isCancelled {
                self?.place()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func place() {
        guard
            let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                    == displayID
            })
        else { return }
        for window in NSApp.windows where window.styleMask.contains(.titled) && window.parent == nil {
            let id = ObjectIdentifier(window)
            if !placed.contains(id) || window.screen != screen {
                window.setFrame(screen.visibleFrame, display: false)
                placed.insert(id)
            }
            if !window.isVisible, window.identifier?.rawValue.hasPrefix(HomeView.windowID) == true {
                window.orderFrontRegardless()
            }
        }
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
        ]
        let letters: [(String, UInt16)] = [
            ("a", 0x00), ("s", 0x01), ("d", 0x02), ("f", 0x03), ("h", 0x04), ("g", 0x05), ("z", 0x06), ("x", 0x07),
            ("c", 0x08), ("v", 0x09), ("b", 0x0B), ("q", 0x0C), ("w", 0x0D), ("e", 0x0E), ("r", 0x0F), ("y", 0x10),
            ("t", 0x11), ("1", 0x12), ("2", 0x13), ("3", 0x14), ("4", 0x15), ("6", 0x16), ("5", 0x17), ("=", 0x18),
            ("9", 0x19), ("7", 0x1A), ("-", 0x1B), ("8", 0x1C), ("0", 0x1D), ("o", 0x1F), ("u", 0x20), ("i", 0x22),
            ("p", 0x23), ("l", 0x25), ("j", 0x26), ("k", 0x28), ("n", 0x2D), ("m", 0x2E), (",", 0x2B), (".", 0x2F),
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
