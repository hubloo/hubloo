import CoreGraphics
import Foundation
import Testing

@testable import ServiceSetup

struct ScratchInstanceTests {
    static let copy = "com.hubloo.app.scratch.rAb12Cd"
    static let arguments = ["/App", "--scratch-service", "/tmp/hvh/r.Ab12Cd/data/hubloo.sock"]

    @Test(arguments: ["com.hubloo.app", "com.hubloo.app.scratch.", "com.hubloo.app.scratchy", "org.example.app"])
    func theAppOfTheUserIgnoresTheArguments(bundleIdentifier: String) {
        #expect(ScratchInstance(arguments: Self.arguments, bundleIdentifier: bundleIdentifier) == nil)
    }

    @Test func anAppWithoutABundleIdentifierIgnoresTheArguments() {
        #expect(ScratchInstance(arguments: Self.arguments, bundleIdentifier: nil) == nil)
    }

    @Test func writesInTheOutboxBesideTheFolderOfTheSocket() throws {
        let instance = try #require(ScratchInstance(arguments: Self.arguments, bundleIdentifier: Self.copy))

        #expect(instance.outbox == "/tmp/hvh/r.Ab12Cd/out")
        #expect(instance.outboxFile("/tmp/hvh/r.Ab12Cd/out/capture-1.png")?.lastPathComponent == "capture-1.png")
        #expect(instance.outboxFile("/tmp/hvh/r.Ab12Cd/out/../data/hubloo.db") == nil)
        #expect(instance.outboxFile("/tmp/hvh/r.Ab12Cd/out/.hidden") == nil)
        #expect(instance.outboxFile("/tmp/hvh/r.Ab12Cd/out") == nil)
        #expect(instance.outboxFile("/Users/someone/Library/hubloo.png") == nil)
        #expect(instance.outboxFile("out/capture.png") == nil)
    }
    @Test func followsTheSocketTheArgumentNames() {
        let instance = ScratchInstance(
            arguments: ["/App", "--scratch-service", "/tmp/scratch/hubloo.sock"], bundleIdentifier: Self.copy)

        #expect(instance?.socketPath == "/tmp/scratch/hubloo.sock")
        #expect(instance?.displayID == nil)
    }

    @Test func showsOnTheDisplayTheArgumentNames() {
        let instance = ScratchInstance(
            arguments: [
                "/App", "--scratch-display", "27", "--scratch-service", "/tmp/scratch/hubloo.sock",
            ], bundleIdentifier: Self.copy)

        #expect(instance?.displayID == 27)
    }

    @Test func leavesTheWindowWhereMacOSPutsItWithoutADisplayNumber() {
        let instance = ScratchInstance(
            arguments: [
                "/App", "--scratch-service", "/tmp/scratch/hubloo.sock", "--scratch-display", "main",
            ], bundleIdentifier: Self.copy)

        #expect(instance?.displayID == nil)
    }

    @Test(arguments: [
        ["/App"],
        ["/App", "--scratch-service"],
        ["/App", "--scratch-service", "relative/hubloo.sock"],
        ["/App", "-NSDocumentRevisionsDebugMode", "YES"],
    ])
    func isTheAppOfTheUserWithoutAnAbsoluteSocket(arguments: [String]) {
        #expect(ScratchInstance(arguments: arguments, bundleIdentifier: Self.copy) == nil)
    }

    @Test func neverDeclaresTheServiceToLaunchd() async throws {
        let installer = ScratchInstaller()

        try installer.register()
        try await installer.unregister()

        #expect(installer.status == .enabled)
    }

    @MainActor
    @Test func countsTheServiceAsEnabled() async {
        let setup = ServiceSetup(installer: ScratchInstaller(), record: FakeRecord(), build: "1.0 (1)")

        await setup.install()

        #expect(setup.state == .enabled)
    }

    @Test func theMainWindowFillsTheDisplayUnderItsMenuBar() {
        let display = CGRect(x: 1512, y: -1117, width: 1728, height: 1087)

        let frame = ScratchInstance.frame(
            of: CGRect(x: 100, y: 100, width: 1180, height: 760), isMain: true, on: display)

        #expect(frame == display)
    }

    @Test func anotherWindowKeepsItsSizeCentredOnTheDisplay() {
        let display = CGRect(x: 1512, y: -1117, width: 1728, height: 1087)

        let frame = ScratchInstance.frame(
            of: CGRect(x: 40, y: 300, width: 900, height: 552), isMain: false, on: display)

        #expect(frame == CGRect(x: 1926, y: -850, width: 900, height: 552))
    }

    @Test func aWindowLargerThanTheDisplayShrinksToIt() {
        let display = CGRect(x: 0, y: 0, width: 1728, height: 1087)

        let frame = ScratchInstance.frame(of: CGRect(x: 0, y: 0, width: 3000, height: 2000), isMain: false, on: display)

        #expect(frame == display)
    }

    @Test func aPointFromTheTopLeftLandsFromTheBottomLeft() {
        #expect(
            ScratchInstance.eventLocation(of: CGPoint(x: 349, y: 380), inWindowOfHeight: 1087)
                == CGPoint(x: 349, y: 707))
    }
}
