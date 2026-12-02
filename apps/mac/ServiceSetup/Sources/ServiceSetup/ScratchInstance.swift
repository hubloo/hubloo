import CoreGraphics
import Foundation

/// ScratchInstance is a copy of the app run beside the one of the user, for the visual checks of the
/// developers (docs/conventions/testing.md): launched with `--scratch-service <socket>`, it follows
/// the service listening on that socket, one the harness started on a copy of the data, and leaves
/// this Mac alone. It registers neither the service nor a login item, checks for no update, sends no
/// notification, puts nothing in the menu bar, and keeps its cache, its settings and its secrets in
/// memory, away from the keychain and iCloud. With `--scratch-display <id>`, it shows its window on
/// that display, a virtual one nobody sees, and never comes to the front.
///
/// Only a copy the harness made is one: its bundle identifier starts with `com.hubloo.app.scratch.`.
/// The app of the user ignores the arguments, whoever passes them.
public struct ScratchInstance: Equatable, Sendable {
    /// The argument that names the socket of the scratch service.
    public static let argument = "--scratch-service"
    /// The argument that names the display the window shows on.
    public static let displayArgument = "--scratch-display"
    /// What the bundle identifier of a copy the harness made starts with.
    public static let bundlePrefix = "com.hubloo.app.scratch."

    /// The socket of the scratch service, an absolute path.
    public let socketPath: String
    /// The display the window shows on, a CGDirectDisplayID; nil leaves it where macOS puts it.
    public let displayID: UInt32?

    /// The scratch instance the arguments ask for, or nil for the app of the user: a copy the
    /// harness made, given the argument followed by an absolute path.
    public init?(arguments: [String], bundleIdentifier: String?) {
        guard let bundleIdentifier, bundleIdentifier.hasPrefix(Self.bundlePrefix),
            bundleIdentifier.count > Self.bundlePrefix.count,
            let index = arguments.firstIndex(of: Self.argument), index + 1 < arguments.count
        else { return nil }
        let path = arguments[index + 1]
        guard path.hasPrefix("/") else { return nil }
        socketPath = path
        displayID = arguments.firstIndex(of: Self.displayArgument).flatMap { index in
            index + 1 < arguments.count ? UInt32(arguments[index + 1]) : nil
        }
    }

    /// The scratch instance the process was launched as, or nil.
    public static let current = ScratchInstance(
        arguments: CommandLine.arguments, bundleIdentifier: Bundle.main.bundleIdentifier)

    /// The folder the instance writes what the harness asks for, its answers and its captures: `out`,
    /// beside the folder of the socket, in the folder of the run.
    public var outbox: String {
        URL(filePath: socketPath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "out").standardizedFileURL.path(percentEncoded: false)
    }

    /// The file of the outbox path names, or nil when path names any other: a file right in the
    /// outbox, by a plain name. The instance writes nowhere else.
    public func outboxFile(_ path: String) -> URL? {
        let url = URL(filePath: path).standardizedFileURL
        let name = url.lastPathComponent
        guard path.hasPrefix("/"),
            url.deletingLastPathComponent().path(percentEncoded: false).trimmingSuffix("/") == outbox,
            let first = name.first, first.isLetter || first.isNumber,
            name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
        else { return nil }
        return url
    }

    /// The frame a window of a scratch instance takes on its display, given the frame of the display
    /// under its menu bar: the main window fills it; any other keeps its size, as much of it as the
    /// display holds, centred on it.
    public static func frame(of window: CGRect, isMain: Bool, on display: CGRect) -> CGRect {
        if isMain { return display }
        let size = CGSize(width: min(window.width, display.width), height: min(window.height, display.height))
        return CGRect(
            x: (display.midX - size.width / 2).rounded(.down), y: (display.midY - size.height / 2).rounded(.down),
            width: size.width, height: size.height)
    }

    /// Where an event lands in a window, in the coordinates of AppKit, origin bottom left, for a point
    /// the harness counts from the top left corner of the window, as it gives frames.
    public static func eventLocation(of point: CGPoint, inWindowOfHeight height: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: height - point.y)
    }
}

extension String {
    fileprivate func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}

/// ScratchInstaller is the ServiceInstaller of a scratch instance: its service runs already, started
/// by the harness, so the job counts as enabled and nothing is ever declared to launchd.
public struct ScratchInstaller: ServiceInstaller {
    public init() {}

    public var status: ServiceStatus { .enabled }

    public func register() throws {}

    public func unregister() async throws {}
}
