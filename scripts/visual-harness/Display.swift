import AppKit
import CoreGraphics

/// VirtualDisplay is a display that exists only for the process holding it: macOS lays windows out
/// on it as on a screen, and nobody sees it.
///
/// macOS removes a virtual display when its object is released, or when the process holding it
/// ends, but only while the session is unlocked and its displays awake: past a lock, it keeps the
/// display until the session comes back, whoever held it. So the harness creates one only then, and
/// releases it only then (Session).
final class VirtualDisplay {
    let id: CGDirectDisplayID
    // The display lives as long as this object holds it.
    private var display: CGVirtualDisplay?

    /// A display of width × height points, drawn at scale pixels per point.
    init(width: Int, height: Int, scale: Int) throws {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = DispatchQueue.main
        descriptor.name = HarnessDisplay.name
        descriptor.maxPixelsWide = UInt32(width * scale)
        descriptor.maxPixelsHigh = UInt32(height * scale)
        // About the density of a MacBook Pro: 254 pixels per inch.
        descriptor.sizeInMillimeters = CGSize(
            width: Double(width * scale) / 10, height: Double(height * scale) / 10)
        descriptor.vendorID = HarnessDisplay.vendorID
        descriptor.productID = HarnessDisplay.productID
        // One serial per size, the next free one: macOS keeps one arrangement per serial, and two
        // harnesses running at once each get their own display.
        descriptor.serialNum = Self.freeSerial(base: UInt32(width) << 16 | UInt32(height))
        descriptor.terminationHandler = { _, _ in }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = scale > 1 ? 1 : 0
        settings.modes = [CGVirtualDisplayMode(width: UInt32(width), height: UInt32(height), refreshRate: 60)]
        guard let display = CGVirtualDisplay(descriptor: descriptor), display.displayID != 0, display.apply(settings)
        else {
            throw HarnessError("macOS refused the virtual display")
        }
        self.display = display
        id = display.displayID
    }

    private static func freeSerial(base: UInt32) -> UInt32 {
        let taken = Set(HarnessDisplay.online.map { CGDisplaySerialNumber($0) })
        var serial = base
        while taken.contains(serial) { serial &+= 1 }
        return serial
    }

    /// The bounds of the display in the global space of the displays, in points, origin top left.
    var bounds: CGRect { CGDisplayBounds(id) }

    /// Waits until macOS lists the display with its mode: a new display takes a moment to come up.
    func waitUntilOnline(timeout: TimeInterval = 10) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if CGDisplayIsOnline(id) != 0, bounds.width > 0 { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        throw HarnessError("the virtual display \(id) did not come online")
    }

    /// Asks macOS to move the display to the far corner of the displays of the user, where the pointer
    /// has the least edge to cross onto it, then waits until the display settled, wherever macOS put
    /// it: macOS places a display as near the place asked as it may, touching another without
    /// overlapping it, so a corner that touches no display, or one another harness took, moves it
    /// elsewhere. A window placed on the display before it settled would land on another. The
    /// display counts as moved once it left where it stood, or once macOS reported the arrangement
    /// applied: steady reads before that prove only that it has not moved yet. The arrangement holds
    /// only while this process runs. Fails if the display overlaps another, or within timeout.
    func moveAway(timeout: TimeInterval = 10) throws {
        let id = id
        let union = Display.online.filter { !HarnessDisplay.isHarness($0) }.map { CGDisplayBounds($0) }
            .reduce(CGRect.null) { $0.union($1) }
        guard !union.isNull else { return }
        let target = CGPoint(x: union.maxX, y: union.maxY)
        let initial = bounds.origin
        let reports = Reconfigurations()
        let info = Unmanaged.passUnretained(reports).toOpaque()
        let callback: CGDisplayReconfigurationCallBack = { _, flags, info in
            guard let info, !flags.contains(.beginConfigurationFlag) else { return }
            Unmanaged<Reconfigurations>.fromOpaque(info).takeUnretainedValue().applied += 1
        }
        CGDisplayRegisterReconfigurationCallback(callback, info)
        defer { CGDisplayRemoveReconfigurationCallback(callback, info) }
        let moved = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            var config: CGDisplayConfigRef?
            if CGBeginDisplayConfiguration(&config) == .success {
                CGConfigureDisplayOrigin(config, id, Int32(target.x), Int32(target.y))
                if CGCompleteDisplayConfiguration(config, .forAppOnly) != .success {
                    CGCancelDisplayConfiguration(config)
                }
            }
            moved.signal()
        }
        let deadline = Date().addingTimeInterval(timeout)
        guard moved.wait(timeout: .now() + timeout) == .success else {
            throw HarnessError("macOS did not arrange the virtual display within \(Int(timeout)) s")
        }
        while initial != target, bounds.origin == initial, reports.applied == 0 {
            guard Date() < deadline else {
                throw HarnessError(
                    "macOS did not apply the arrangement of the virtual display within \(Int(timeout)) s")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        try waitUntilSettled(before: deadline)
        withExtendedLifetime(reports) {}
        let overlapped = Display.online.filter { $0 != id }.filter { other in
            let shared = CGDisplayBounds(other).intersection(bounds)
            return !shared.isNull && shared.width > 0 && shared.height > 0
        }
        guard overlapped.isEmpty else {
            throw HarnessError("the virtual display at \(bounds) overlaps the displays \(overlapped)")
        }
    }

    /// Waits until the bounds of the display read the same five times in a row, 50 ms apart.
    private func waitUntilSettled(before deadline: Date) throws {
        var last = bounds
        var steady = 0
        while steady < 5 {
            guard Date() < deadline else { throw HarnessError("the virtual display did not settle, at \(bounds)") }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let now = bounds
            steady = now == last ? steady + 1 : 0
            last = now
        }
    }

    /// Releases the display and waits until macOS removed it; false if it is still there after
    /// timeout.
    func release(timeout: TimeInterval = 10) -> Bool {
        display = nil
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !Display.online.contains(id) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }
}

/// Reconfigurations counts the arrangements of the displays macOS reports applied, which its callback
/// tells on the run loop of the thread that registered it.
private final class Reconfigurations {
    var applied = 0
}

/// HarnessDisplay recognizes the displays of the harness among those macOS knows: they claim a
/// vendor and a product no real display has.
enum HarnessDisplay {
    static let name = "Hubloo Visual Harness"
    static let vendorID: UInt32 = 0x4855
    static let productID: UInt32 = 0x0B10

    static func isHarness(_ id: CGDirectDisplayID) -> Bool {
        CGDisplayVendorNumber(id) == vendorID && CGDisplayModelNumber(id) == productID
            && CGDisplayIsBuiltin(id) == 0
    }

    /// The displays of the harness online, held by a process or left behind.
    static var online: [CGDirectDisplayID] {
        Display.online.filter(isHarness)
    }

    /// Removes the displays of the harness that no process holds any more, those of held aside: it
    /// turns them off, as unplugging a display does. Only while the session is awake; it returns the
    /// displays still there.
    static func removeLeftovers(keeping held: Set<CGDirectDisplayID>, timeout: TimeInterval = 10) throws
        -> [CGDirectDisplayID]
    {
        guard Session.isAwake else { throw HarnessError(Session.notAwake) }
        let leftovers = online.filter { !held.contains($0) }
        guard !leftovers.isEmpty else { return [] }
        guard let enable = configureDisplayEnabled else {
            throw HarnessError("this macOS has no CGSConfigureDisplayEnabled to turn the displays off")
        }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else {
            throw HarnessError("macOS refused to change the displays")
        }
        for id in leftovers where isHarness(id) { _ = enable(config, id, false) }
        guard CGCompleteDisplayConfiguration(config, .forSession) == .success else {
            CGCancelDisplayConfiguration(config)
            throw HarnessError("macOS refused to turn the displays off")
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, online.contains(where: leftovers.contains) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return online.filter(leftovers.contains)
    }

    /// CGSConfigureDisplayEnabled, which CoreGraphics exports without a header: it turns a display
    /// on or off within a configuration.
    private typealias ConfigureDisplayEnabled =
        @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError

    private static var configureDisplayEnabled: ConfigureDisplayEnabled? {
        let handle = dlopen(nil, RTLD_NOW)
        for name in ["CGSConfigureDisplayEnabled", "SLSConfigureDisplayEnabled"] {
            if let symbol = dlsym(handle, name) { return unsafeBitCast(symbol, to: ConfigureDisplayEnabled.self) }
        }
        return nil
    }
}

/// Session tells whether macOS changes its displays now: not while the session is locked, nor while
/// its displays sleep, when it holds every change until they come back.
enum Session {
    static var isLocked: Bool {
        let info = CGSessionCopyCurrentDictionary() as? [String: Any]
        return info?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static var isAsleep: Bool {
        CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }

    static var isAwake: Bool { !isLocked && !isAsleep }

    static let notAwake =
        "the Mac is locked or its displays sleep: macOS adds and removes no display until they come back"

    /// One word for the script: locked, asleep or awake.
    static var state: String {
        isLocked ? "locked" : isAsleep ? "asleep" : "awake"
    }
}

/// Display reads the displays macOS knows.
enum Display {
    /// The displays online.
    static var online: [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &displays, &count)
        return Array(displays.prefix(Int(count)))
    }

    /// The frame of a display in the coordinates of AppKit, origin bottom left of the main display.
    static func appKitFrame(of id: CGDirectDisplayID) -> CGRect {
        let bounds = CGDisplayBounds(id)
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(x: bounds.minX, y: mainHeight - bounds.maxY, width: bounds.width, height: bounds.height)
    }
}

/// HarnessError is a failure the harness reports in words and exits on.
struct HarnessError: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}
