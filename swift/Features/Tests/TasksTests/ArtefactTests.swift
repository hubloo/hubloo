import DesignSystem
import FeatureTesting
import Foundation
import Kit
import SwiftUI
import Testing

@testable import Tasks

private func artefact(
    _ name: String, _ kind: Hubloo_V1_ArtefactKind = .file, path: String = "", url: String = ""
) -> Hubloo_V1_Artefact {
    .with {
        $0.id = name
        $0.name = name
        $0.kind = kind
        $0.path = path
        $0.url = url
    }
}

@MainActor @Suite struct ArtefactFilesTests {
    private let transport = FakeTransport()

    /// board is the board of a service that holds no space.
    private func board() async -> Store {
        transport.on("GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse())
        let store = await Store.connected(machine: "mac", transport: transport)
        store.followTasks(of: "mac")
        await eventually("the spaces") { store.tasks.spaces != nil }
        return store
    }

    /// file writes a file of its own named name, holding content.
    private func file(_ name: String, _ content: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(content.utf8).write(to: url)
        return url
    }

    @Test func anArtefactIsAFileOrALink() {
        #expect(ArtefactSource.allCases.map(\.title) == ["File…", "Link…"])
        let (file, link) = (ArtefactFiles(), ArtefactFiles())
        file.ask(for: .file)
        #expect(file.isImporting && !file.isLinking)
        link.ask(for: .link)
        #expect(link.isLinking && !link.isImporting)
    }

    @Test func aFileGoesUnderItsNameAndOneThatDoesNotIsNamed() async throws {
        let store = await board()
        transport.on("POST", "/v1/tasks/tsk_1/artefacts/file", answer: Hubloo_V1_AddLinkResponse())
        let files = ArtefactFiles()
        let good = try file("Écran du proche.txt", "Hello")
        let missing = good.deletingLastPathComponent().appending(path: "Gone.mov")

        await files.add([missing, good], to: "tsk_1", in: store.tasks)

        #expect(files.failure == "Gone.mov", "the user learns which one")
        let sent = transport.requests.filter { $0.method == "POST" }
        #expect(sent.map(\.body) == [Data("Hello".utf8)], "the others still go")
        #expect(sent.first?.path.removingPercentEncoding?.contains("name=Écran du proche.txt") == true)
    }

    @Test func aLinkTheServiceRefusesIsNamed() async {
        let store = await board()
        let files = ArtefactFiles()
        await files.link("figma.com/file", to: "tsk_1", in: store.tasks)
        #expect(files.failure == "https://figma.com/file")
    }

    @Test func quickLookShowsTheFilesUnderTheirNames() throws {
        let files = ArtefactFiles()
        let all = [
            artefact("figma.com", .link, url: "https://figma.com"),
            artefact("Map.png", .image, path: "/data/artefacts/a/b.png"),
            artefact("Ride.mov", .video, path: "/data/artefacts/a/c.mov"),
        ]
        var opened: [URL] = []
        let openURL = OpenURLAction { url in
            opened.append(url)
            return .handled
        }

        files.open(all[2], among: all, openURL: openURL)

        let preview = try #require(files.preview)
        #expect(preview.files.map(\.title) == ["Map.png", "Ride.mov"], "a link has no file to show")
        #expect(preview.files.map(\.previewItemTitle) == ["Map.png", "Ride.mov"])
        #expect(preview.files.map { $0.url.lastPathComponent } == ["b.png", "c.mov"])
        #expect(preview.selected == 1)
        #expect(opened.isEmpty)
    }

    @Test func aLinkOpensOutsideTheApp() {
        let files = ArtefactFiles()
        var opened: [URL] = []
        let openURL = OpenURLAction { url in
            opened.append(url)
            return .handled
        }
        let link = artefact("figma.com", .link, url: "https://figma.com/file")
        files.open(link, among: [link], openURL: openURL)
        files.open(artefact("Script", .link, url: "file:///bin/sh"), among: [], openURL: openURL)
        #expect(opened == [URL(string: "https://figma.com/file")], "a link that is not to the web opens nothing")
        #expect(files.preview == nil)
    }

    @Test func aTextShowsItsFirstLines() throws {
        let long = (1...40).map { "line \($0)" }.joined(separator: "\n")
        let text = try file("Report.md", "\n" + long)
        #expect(ArtefactLook.isText(text))
        let start = try #require(ArtefactLook.start(of: text))
        #expect(start.hasPrefix("line 1\nline 2\n"))
        #expect(start.split(separator: "\n").count < 40, "a tile shows the start alone")
        #expect(ArtefactLook.start(of: try file("Empty.txt", "\n\n")) == nil)
        #expect(ArtefactLook.start(of: text.deletingLastPathComponent().appending(path: "Gone.txt")) == nil)
    }

    @Test(arguments: [
        ("a.md", true), ("a.json", true), ("a.html", false), ("a.rtf", false), ("a.pdf", false), ("a", false),
    ])
    func aPageOfTheWebOrARichTextIsDrawnRatherThanWritten(name: String, isText: Bool) {
        #expect(ArtefactLook.isText(URL(filePath: "/tmp/\(name)")) == isText)
    }

    @Test func aRowHoldsFiveTilesAtMost() {
        #expect(ArtefactGrid.columns(in: 0) == 1)
        #expect(ArtefactGrid.columns(in: Size.fileTileMinimum) == 1)
        #expect(ArtefactGrid.columns(in: Size.fileTileMinimum * 2 + Spacing.m) == 2)
        #expect(ArtefactGrid.columns(in: Size.windowWidth * 2) == ArtefactGrid.columnCount)
    }
}
