// The native half of scripts/visual-harness.sh: it holds the virtual display, launches the app
// under test in the background, checks where its windows lie and hands it the commands of the
// harness. The script runs one command per invocation; `display` alone keeps running, until it is
// told to stop.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

let usage = """
    usage: visual-harness-helper <command> …
      display <w> <h> <scale> <ready file> hold a virtual display until SIGTERM; its id and bounds go to ready file
      state                                locked, asleep or awake: macOS changes no display unless awake
      displays                             the displays of the harness online: id, serial, bounds
      remove-leftovers [<held id>…]        turn off the displays of the harness but the held ones
      frame <display id>                   the AppKit frame of a display: x y w h
      launch <app> <arg>…                  launch a new instance of app in the background, print its pid
      windows <pid>                        the windows of pid: number, layer, bounds
      check <pid> <display id>             fail unless every window of pid on screen lies on the display
      watch <pid> <display id> <seconds>   check every 10 ms, until seconds passed or a window of pid is
                                           off the display; the harness stops it once the launch is over
      frontmost                            the pid and bundle of the frontmost app
      wake <pid>                           make SwiftUI in pid build its accessibility elements
      permissions                          what macOS lets the harness do, asking nothing
      run <socket> <timeout> <command> <argument>…
                                           run a command in the scratch app following socket, print its answer
    """

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("visual-harness: \(message)\n".utf8))
    exit(1)
}

func int(_ text: String, _ name: String) -> Int {
    guard let value = Int(text) else { fail("\(name) is not a number: \(text)") }
    return value
}

/// Holds a virtual display until the process is told to stop, then releases it. macOS removes a
/// display only while the session is awake: told to stop past a lock, the process waits for the
/// session to come back before it releases the display, so that it never leaves one behind.
@MainActor func holdDisplay(width: Int, height: Int, scale: Int, ready: String) throws -> Never {
    guard Session.isAwake else { throw HarnessError(Session.notAwake) }
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let display = try VirtualDisplay(width: width, height: height, scale: scale)
    try display.waitUntilOnline()
    try display.moveAway()
    let bounds = display.bounds
    let line = "\(display.id) \(Int(bounds.minX)) \(Int(bounds.minY)) \(Int(bounds.width)) \(Int(bounds.height))\n"
    try line.write(toFile: ready, atomically: true, encoding: .utf8)
    var sources: [DispatchSourceSignal] = []
    for signo in [SIGTERM, SIGINT, SIGHUP] {
        signal(signo, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signo, queue: .main)
        source.setEventHandler { release(display) }
        source.resume()
        sources.append(source)
    }
    withExtendedLifetime((display, sources)) { NSApp.run() }
    exit(0)
}

/// Releases display once the session is awake, and exits.
@MainActor func release(_ display: VirtualDisplay) -> Never {
    while !Session.isAwake { RunLoop.current.run(until: Date().addingTimeInterval(2)) }
    guard display.release() else { fail("macOS still lists the virtual display \(display.id)") }
    exit(0)
}

/// Launches a new instance of the app at path, never in front, and prints its pid.
@MainActor func launch(_ path: String, arguments: [String]) throws {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.createsNewApplicationInstance = true
    configuration.addsToRecentItems = false
    configuration.promptsUserIfNeeded = false
    configuration.arguments = arguments
    // Written by the completion handler, read once the run loop saw it written.
    nonisolated(unsafe) var result: Result<NSRunningApplication, Error>?
    NSWorkspace.shared.openApplication(at: URL(filePath: path), configuration: configuration) { app, error in
        result = app.map(Result.success) ?? .failure(error ?? HarnessError("the app did not launch"))
    }
    while result == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    switch result {
    case .success(let app): print(app.processIdentifier)
    case .failure(let error): throw error
    case nil: break
    }
}

/// The commands that do the same twice as once, which a request lost or late may ask again.
let repeatable: Set<String> = ["capture", "dump", "open-session", "scroll", "resize"]

/// Runs a command in the scratch app following socket, and prints what it answers, which it writes in
/// the outbox of the run; a command the app refuses fails. A repeatable command the app has not
/// answered within timeout is asked again once, and the first answer to either request counts: the
/// app may be busy, a first capture waits for ScreenCaptureKit, and a notification may be lost.
func run(socket: String, timeout: TimeInterval, command: String, arguments: [String]) throws {
    // The app writes in the outbox of the run alone: `out`, beside the folder of the socket.
    let outbox = URL(filePath: socket).deletingLastPathComponent().deletingLastPathComponent().appending(path: "out")
    var replies: [String] = []
    defer { for reply in replies { try? FileManager.default.removeItem(atPath: reply) } }
    let attempts = repeatable.contains(command) ? 2 : 1
    let started = Date()
    for _ in 0..<attempts {
        let reply = outbox.appending(path: "reply-\(UUID().uuidString)").standardizedFileURL
            .path(percentEncoded: false)
        replies.append(reply)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.hubloo.app.scratch.command"), object: socket,
            userInfo: ["command": command, "arguments": arguments, "reply": reply], deliverImmediately: true)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for reply in replies {
                guard let answer = try? String(contentsOfFile: reply, encoding: .utf8) else { continue }
                let lines = answer.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                let output = lines.count > 1 ? String(lines[1]) : ""
                guard lines.first == "ok" else { throw HarnessError(output) }
                if !output.isEmpty { print(output) }
                return
            }
            usleep(20_000)
        }
    }
    throw HarnessError(
        "the app did not answer \(command) within \(Int(Date().timeIntervalSince(started))) s, asked \(attempts) time(s)"
    )
}

func check(pid: pid_t, display: CGDirectDisplayID) throws {
    let bounds = CGDisplayBounds(display)
    let outside = WindowList.windows(of: pid).filter { window in
        // The bounds of a window take its border, a point beyond its frame.
        window.isOnScreen && window.bounds.width > 1 && !bounds.contains(window.bounds.insetBy(dx: 2, dy: 2))
    }
    guard outside.isEmpty else {
        throw HarnessError(
            "windows of \(pid) outside the virtual display \(bounds): "
                + outside.map { "\($0.id) \($0.bounds)" }.joined(separator: ", "))
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { fail(usage) }
let rest = Array(arguments.dropFirst())

do {
    switch (command, rest.count) {
    case ("display", 4):
        try holdDisplay(
            width: int(rest[0], "width"), height: int(rest[1], "height"), scale: int(rest[2], "scale"), ready: rest[3])
    case ("state", 0):
        print(Session.state)
    case ("displays", 0):
        for id in HarnessDisplay.online {
            print("\(id) serial=\(String(CGDisplaySerialNumber(id), radix: 16)) \(CGDisplayBounds(id))")
        }
    case ("remove-leftovers", _):
        let held = Set(rest.map { CGDirectDisplayID(int($0, "display")) })
        let remaining = try HarnessDisplay.removeLeftovers(keeping: held)
        guard remaining.isEmpty else {
            fail("macOS still lists the displays \(remaining.map(String.init).joined(separator: " "))")
        }
    case ("frame", 1):
        let frame = Display.appKitFrame(of: CGDirectDisplayID(int(rest[0], "display")))
        print("\(Int(frame.minX)) \(Int(frame.minY)) \(Int(frame.width)) \(Int(frame.height))")
    case ("launch", 1...):
        try launch(rest[0], arguments: Array(rest.dropFirst()))
    case ("windows", 1):
        for window in WindowList.windows(of: pid_t(int(rest[0], "pid"))) {
            print("\(window.id) layer=\(window.layer) onscreen=\(window.isOnScreen) \(window.bounds)")
        }
    case ("watch", 3):
        let pid = pid_t(int(rest[0], "pid"))
        let display = CGDirectDisplayID(int(rest[1], "display"))
        let deadline = Date().addingTimeInterval(TimeInterval(int(rest[2], "seconds")))
        while Date() < deadline {
            try check(pid: pid, display: display)
            usleep(10_000)
        }
    case ("check", 2):
        try check(pid: pid_t(int(rest[0], "pid")), display: CGDirectDisplayID(int(rest[1], "display")))
    case ("wake", 1):
        // SwiftUI builds the accessibility elements of its views once a client of accessibility asks
        // the app something; the commands of the app read them from inside. Asking needs the
        // permission, which is only read here, never requested.
        guard AXIsProcessTrusted() else {
            fail("the terminal lacks Accessibility: dump and press see only the frame of the window")
        }
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(pid_t(int(rest[0], "pid"))), kAXWindowsAttribute as CFString, &windows)
    case ("permissions", 0):
        print("accessibility: \(AXIsProcessTrusted()) (optional: dump and press read the views of SwiftUI with it)")
        print("screen recording: \(CGPreflightScreenCaptureAccess()) (not needed: the app captures its own windows)")
    case ("frontmost", 0):
        let app = NSWorkspace.shared.frontmostApplication
        print("\(app?.processIdentifier ?? 0) \(app?.bundleIdentifier ?? "-")")
    case ("run", 3...):
        try run(
            socket: rest[0], timeout: TimeInterval(int(rest[1], "timeout")), command: rest[2],
            arguments: Array(rest.dropFirst(3)))
    default:
        fail(usage)
    }
} catch {
    fail("\(error)")
}
