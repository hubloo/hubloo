import Foundation
import Testing

@testable import DesignSystem

/// What a card opens: the addresses of the agent, through the rule of the links, and the files of the
/// worksite, a document in its app and never a program, which shows in the Finder instead.
@Suite struct SafeFileTests {
    private let folder = FileManager.default.temporaryDirectory.appending(
        path: "ds-safe-files-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// Writes a file of the folder, with permissions.
    private func file(_ name: String, permissions: Int = 0o644) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        #expect(
            FileManager.default.createFile(
                atPath: url.path(percentEncoded: false), contents: Data("echo hi".utf8),
                attributes: [.posixPermissions: permissions]))
        return url
    }

    @Test func aLinkThatNamesAUserBeforeItsHostOpensNothing() throws {
        #expect(SafeLink.allows(try #require(URL(string: "https://github.com/acme/api"))))
        #expect(SafeLink.allows(try #require(URL(string: "mailto:team@example.com"))))
        #expect(!SafeLink.allows(try #require(URL(string: "https://github.com@evil.example/login"))))
        #expect(!SafeLink.allows(try #require(URL(string: "https://user:secret@example.com"))))
        #expect(!SafeLink.allows(try #require(URL(string: "file:///etc/passwd"))))
        #expect(!SafeLink.allows(try #require(URL(string: "x-apple.systempreferences:com.apple.preference"))))
    }

    @Test func aDocumentOfTheWorksiteOpensInItsApp() throws {
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(SafeFile.opens(try file("notes.md")))
        #expect(SafeFile.opens(try file("report.pdf")))
        #expect(SafeFile.opens(folder), "a folder opens in the Finder")
    }

    @Test func aProgramOfTheWorksiteNeverOpensFromACard() throws {
        defer { try? FileManager.default.removeItem(at: folder) }

        let programs = [
            "run.command", "build.sh", "x.tool", "shell.terminal", "flow.workflow", "setup.pkg", "a.webloc",
        ]
        for name in programs {
            #expect(!SafeFile.opens(try file(name)), "\(name)")
        }
        #expect(!SafeFile.opens(try file("deploy", permissions: 0o755)), "a file with an execute bit")
        let app = folder.appending(path: "Tool.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(!SafeFile.opens(app), "an app bundle")
        let link = folder.appending(path: "notes.md", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: try file("hidden.command"))
        #expect(!SafeFile.opens(link), "a link is judged by what it points to")
        #expect(!SafeFile.opens(try #require(URL(string: "https://example.com"))), "a file only")
    }
}
