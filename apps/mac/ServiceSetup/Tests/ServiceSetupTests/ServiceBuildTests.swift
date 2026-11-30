import Foundation
import Testing

@testable import ServiceSetup

struct ServiceBuildTests {
    let helpers = [URL(filePath: "/App/Contents/Helpers/hubloo"), URL(filePath: "/App/Contents/Helpers/hubloo-runner")]

    @Test func namesTheAppItsVersionAndTheIdentityOfEachHelper() {
        let build = ServiceBuild.describe(appPath: "/App", version: "1.0 (1)", helpers: helpers) {
            $0.lastPathComponent == "hubloo" ? "aa" : "bb"
        }

        #expect(build == "/App 1.0 (1) aa bb")
    }

    @Test func changesWhenAHelperIsSignedAgain() {
        let before = ServiceBuild.describe(appPath: "/App", version: "1.0 (1)", helpers: helpers) { _ in "aa" }
        let after = ServiceBuild.describe(appPath: "/App", version: "1.0 (1)", helpers: helpers) {
            $0.lastPathComponent == "hubloo" ? "cc" : "aa"
        }

        #expect(before != after)
    }

    @Test func leavesOutAHelperWithoutIdentity() {
        let build = ServiceBuild.describe(appPath: "/App", version: "1.0 (1)", helpers: helpers) { _ in nil }

        #expect(build == "/App 1.0 (1)")
    }

    @MainActor
    @Test func registersAgainWhenARebuiltHelperKeepsTheVersion() async {
        let installer = FakeInstaller(status: .enabled)
        let record = FakeRecord()
        let first = ServiceBuild.describe(appPath: "/App", version: "1.0 (1)", helpers: helpers) { _ in "aa" }
        await ServiceSetup(installer: installer, record: record, build: first).install()
        let rebuilt = ServiceBuild.describe(appPath: "/App", version: "1.0 (1)", helpers: helpers) { _ in "bb" }

        await ServiceSetup(installer: installer, record: record, build: rebuilt).install()

        #expect(installer.calls == [.unregister, .register, .unregister, .register])
        #expect(record.registeredBuild(of: ServiceSetup.label) == rebuilt)
    }
}

struct CodeIdentityTests {
    @Test func readsTheCodeDirectoryHashOfSignedCode() throws {
        let identity = try #require(CodeIdentity.of(URL(filePath: "/usr/bin/true")))

        #expect(identity.count == 40)
        #expect(identity.allSatisfy { $0.isHexDigit })
    }

    @Test func followsTheCodeWhereverItLies() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let copy = directory.appending(path: "true")
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: copy)

        #expect(CodeIdentity.of(copy) == CodeIdentity.of(URL(filePath: "/usr/bin/true")))
    }

    @Test func tellsTwoProgramsApart() {
        #expect(CodeIdentity.of(URL(filePath: "/usr/bin/true")) != CodeIdentity.of(URL(filePath: "/usr/bin/false")))
    }

    @Test func hasNoneForWhatIsNotCode() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let text = directory.appending(path: "text")
        try Data("not code".utf8).write(to: text)

        #expect(CodeIdentity.of(text) == nil)
        #expect(CodeIdentity.of(directory.appending(path: "missing")) == nil)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
