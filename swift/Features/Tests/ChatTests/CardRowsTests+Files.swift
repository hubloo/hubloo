import Foundation
import Testing

@testable import Chat

/// What the context of a card hands the Mac of the files of its folder: a file opened, a file
/// selected in the Finder and a Terminal opened at a folder, only inside the folder, links
/// resolved, and on this Mac.
extension CardRowsTests {
    @Test func theContextShowsAFileOfItsFolderInTheFinderOnThisMacAlone() throws {
        let root = try worksite()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = Opened()
        let context = opened.context(root)

        #expect(context.revealFile("project.yml"))
        #expect(context.revealFile("out/build"), "a folder, selected in its own")
        for path in ["../", "../project.yml", "out/../../x", "/etc/hosts", "missing.txt", ""] {
            #expect(!context.revealFile(path), "\(path)")
        }
        #expect(!opened.context(root, isLocal: false).revealFile("project.yml"), "a session of another machine")
        #expect(opened.handed == ["reveal project.yml", "reveal build"])
    }

    @Test func theContextOpensATerminalAtAFolderOfItsFolderAlone() async throws {
        let files = FileManager.default
        let root = try worksite()
        let away = files.temporaryDirectory.appendingPathComponent("away-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? files.removeItem(at: root)
            try? files.removeItem(at: away)
        }
        try files.createDirectory(at: away.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: root.appendingPathComponent("away").path, withDestinationPath: away.path)
        let opened = Opened()
        let context = opened.context(root)

        #expect(await context.openTerminal("."))
        #expect(await context.openTerminal("out/build/"))
        #expect(await context.openTerminal("../") == false, "a folder out of the worksite")
        #expect(await context.openTerminal("inside") == false, "a link to a folder of the worksite")
        #expect(await context.openTerminal("inside/") == false, "a link, named as a folder")
        #expect(await context.openTerminal("away/sub") == false, "a folder under a link that leads out")
        #expect(await context.openTerminal("project.yml") == false, "a file")
        #expect(await context.openTerminal("missing") == false)
        #expect(await opened.context(root, isLocal: false).openTerminal(".") == false, "another machine")
        #expect(opened.handed == ["terminal \(root.lastPathComponent)", "terminal build"])
    }

    @Test func theContextRefusesAFileWhoseLinksLeadOutOfItsFolder() throws {
        let files = FileManager.default
        let root = try worksite()
        let away = files.temporaryDirectory.appendingPathComponent("away-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? files.removeItem(at: root)
            try? files.removeItem(at: away)
        }
        try files.createDirectory(at: away, withIntermediateDirectories: true)
        try Data("key".utf8).write(to: away.appendingPathComponent("secret.txt"))
        let link = { (name: String, target: String) in
            try files.createSymbolicLink(atPath: root.appendingPathComponent(name).path, withDestinationPath: target)
        }
        try link("secret.txt", away.appendingPathComponent("secret.txt").path)
        try link("away", away.path)
        try link("lost", away.appendingPathComponent("gone").path)
        try link("doc.yml", "project.yml")
        let opened = Opened()
        let context = opened.context(root)

        for path in ["secret.txt", "away", "away/secret.txt", "away/later.txt", "lost", "lost/later.txt"] {
            #expect(context.worksiteFile(path) == nil, "\(path): its links lead out of the worksite, or nowhere")
            #expect(!context.openFile(path), "\(path)")
            #expect(!context.revealFile(path), "\(path)")
        }
        #expect(context.worksiteFile("doc.yml") != nil, "a link to a file of the worksite")
        #expect(context.worksiteFile("inside/later.txt") != nil, "a file still to come under a link inside")
        #expect(context.openFile("doc.yml"))
        #expect(context.revealFile("inside"), "a link to a folder of the worksite")
        #expect(opened.handed == ["open doc.yml", "reveal inside"])
    }
}

/// Opened stands for the Mac the context of a card hands its files to: it records what it is handed
/// and opens nothing.
@MainActor
final class Opened {
    private(set) var handed: [String] = []

    /// A context of the worksite root, on this Mac unless isLocal says otherwise, that hands its
    /// files here.
    func context(_ root: URL, isLocal: Bool = true) -> CardContext {
        var context = CardContext(folder: root.path, isLocal: isLocal)
        context.opener = CardOpener(
            open: { self.handed.append("open \($0.lastPathComponent)") },
            reveal: { self.handed.append("reveal \($0.lastPathComponent)") },
            terminal: {
                self.handed.append("terminal \($0.lastPathComponent)")
                return true
            })
        return context
    }
}
