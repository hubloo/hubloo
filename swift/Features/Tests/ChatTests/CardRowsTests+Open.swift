import AppKit
import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The open card: its targets mapped onto the design system, and what a click on each opens on this
/// Mac, never out of the worksite.
extension CardRowsTests {
    /// A card of `open` with a target of every kind.
    static let opening = Hubloo_V1_Card.with {
        $0.cardID = "crd_5"
        $0.toolName = "open"
        $0.title = "The widget, built"
        $0.fallbackText = "Open apps/mac/project.yml"
        $0.symbol = "arrow.up.forward.app"
        $0.state = .shown
        $0.open = .with {
            $0.targets = [
                Self.target(.file, path: "apps/mac/project.yml"),
                Self.target(.finder, path: "out"),
                Self.target(.terminal),
                Self.target(.url, url: "http://localhost:5173", label: "Dev server"),
            ]
        }
    }

    static func target(
        _ kind: Hubloo_V1_OpenTargetKind, path: String = "", url: String = "", label: String = ""
    ) -> Hubloo_V1_OpenTarget {
        .with {
            $0.kind = kind
            $0.path = path
            $0.url = url
            $0.label = label
        }
    }

    /// A worksite in a temporary folder holding a file, folders, a package, a script and a link to
    /// a folder inside it; the caller removes it.
    func worksite() throws -> URL {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("open-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: root.appendingPathComponent("out/build"), withIntermediateDirectories: true)
        try Data("name: app".utf8).write(to: root.appendingPathComponent("project.yml"))
        try files.createDirectory(at: root.appendingPathComponent("Tool.app"), withIntermediateDirectories: true)
        let script = root.appendingPathComponent("build")
        try Data("#!/bin/sh\necho built\n".utf8).write(to: script)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try files.createSymbolicLink(
            atPath: root.appendingPathComponent("inside").path, withDestinationPath: "out/build")
        return root
    }

    /// What a click on target does in the worksite root, as a case and the path it opens.
    func plan(_ target: Hubloo_V1_OpenTarget, in root: URL, isLocal: Bool = true) -> String {
        let context = CardContext(folder: root.path, isLocal: isLocal)
        switch CardRows.openPlan(target, context: context) {
        case .file(let path): return "file \(path)"
        case .reveal(let path): return "reveal \(path)"
        case .terminal(let path): return "terminal \(path)"
        case .page(let url): return "page \(url.absoluteString)"
        case .confirmPage(let url): return "confirm \(url.absoluteString)"
        case .nothing: return "nothing"
        }
    }

    @Test func anOpenCardMapsItsTargetsOntoTheDesignSystem() {
        var open = Self.opening.open
        open.targets += [
            Self.target(.file), Self.target(.url, url: "javascript:alert(1)"), Self.target(.UNRECOGNIZED(9)),
            Self.target(.url, url: "https://user@example.com"),
        ]

        let content = CardRows.openContent(open, context: CardContext(folder: "/Users/you/hubloo", isLocal: true))
        let remote = CardRows.openContent(open, context: CardContext(folder: "/home/you/hubloo"))

        #expect(
            content.targets == [
                .init(kind: .file, location: "apps/mac/project.yml", command: "card/target/0"),
                .init(kind: .finder, location: "out", command: "card/target/1"),
                .init(kind: .terminal, location: "", command: "card/target/2"),
                .init(kind: .web, label: "Dev server", location: "http://localhost:5173", command: "card/target/3"),
            ], "a file without a path, a page it would not open and a kind of a newer service are left out")
        #expect(content.folderName == "hubloo" && content.opensHere)
        #expect(!remote.opensHere, "a session of another machine")
        #expect(CardRows.openTargetIndex("card/target/3") == 3)
        #expect(CardRows.openTargetIndex(CardCommand.open) == nil && CardRows.openTargetIndex("card/target/x") == nil)
    }

    @Test func aProgramOfTheWorksiteIsShownInTheFinderRatherThanOpened() throws {
        let root = try worksite()
        defer { try? FileManager.default.removeItem(at: root) }
        let context = CardContext(folder: root.path, isLocal: true)

        func kind(_ path: String) -> OpenTargetKind? {
            CardRows.openTarget(Self.target(.file, path: path), command: "card/target/0", context: context)?.kind
        }

        #expect(kind("project.yml") == .file, "a document opens in its app")
        #expect(kind("build") == .finder, "a script")
        #expect(kind("Tool.app") == .finder, "an app")
        #expect(kind("missing.txt") == .file, "a file the Finder could not show either")
    }

    @Test func anOpenCardDrawsItsButtonsAndClicksThemOnThisMacAlone() {
        let entry = Self.entry(Self.opening)
        let local = CardRows.layout(
            entry, state: CardRowState(), context: CardContext(folder: "/Users/you/hubloo", isLocal: true), width: 500,
            locale: Self.english)

        let remote = cardLayout(Self.opening)

        #expect(texts(local).contains("Open project.yml") && texts(local).contains("Open Dev server in the browser"))
        #expect(!texts(local).contains(Self.opening.fallbackText), "its targets, not its fallback")
        #expect((0..<4).allSatisfy { hit("card/target/\($0)", in: local) != nil })
        #expect(hit("card/target/2", in: local)?.label == "Open a terminal in hubloo")
        #expect(hit("card/target/0", in: local)?.help == "apps/mac/project.yml")
        #expect(remote.hits.isEmpty, "another machine opens them")
        #expect(texts(remote).contains("Open these from the machine the session runs on."))

        var unknown = Self.opening
        unknown.open.targets = [Self.target(.UNRECOGNIZED(9))]
        #expect(texts(cardLayout(unknown)).contains(Self.opening.fallbackText), "nothing it knows: its fallback")
    }

    @Test func aClickOpensAFileOrAFolderOfTheWorksite() throws {
        let root = try worksite()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(plan(Self.target(.file, path: "project.yml"), in: root) == "file project.yml")
        #expect(plan(Self.target(.file, path: "out"), in: root) == "file out", "a folder given as a file")
        #expect(plan(Self.target(.file, path: "Tool.app"), in: root) == "file Tool.app", "shown in the Finder")
        #expect(plan(Self.target(.finder, path: "out"), in: root) == "file out")
        #expect(plan(Self.target(.finder), in: root) == "file .", "the worksite itself")
        #expect(plan(Self.target(.finder, path: "project.yml"), in: root) == "reveal project.yml", "a file, selected")
        #expect(plan(Self.target(.finder, path: "inside"), in: root) == "file inside", "a link to a folder")
        #expect(plan(Self.target(.terminal), in: root) == "terminal .")
        #expect(plan(Self.target(.terminal, path: "out/build"), in: root) == "terminal out/build")
        #expect(plan(Self.target(.terminal, path: "project.yml"), in: root) == "terminal .", "the folder of a file")
        #expect(plan(Self.target(.terminal, path: "inside"), in: root) == "terminal inside", "the context refuses it")
    }

    @Test func aClickGoesThroughTheSeamsOfTheContextAlone() async throws {
        let root = try worksite()
        defer { try? FileManager.default.removeItem(at: root) }
        let opened = Opened()
        var card = Self.opening
        card.open.targets = [
            Self.target(.file, path: "project.yml"), Self.target(.finder, path: "project.yml"),
            Self.target(.finder, path: "out"), Self.target(.terminal, path: "out/build"),
            Self.target(.terminal, path: "inside"),
        ]
        var state = CardRowState()

        for index in card.open.targets.indices {
            _ = await CardRows.perform(
                CardRows.openCommand(index), entry: Self.entry(card), state: &state,
                context: opened.context(root))
        }

        #expect(opened.handed == ["open project.yml", "reveal project.yml", "open out", "terminal build"])
        #expect(state == CardRowState())
    }

    @Test func aClickOpensNothingOutOfTheWorksiteNorFromAnotherMachine() throws {
        let root = try worksite()
        defer { try? FileManager.default.removeItem(at: root) }

        for path in ["../", "../project.yml", "out/../../x", "/etc/hosts", "missing.txt"] {
            #expect(plan(Self.target(.finder, path: path), in: root) == "nothing", "\(path)")
            #expect(plan(Self.target(.file, path: path), in: root) == "nothing", "\(path)")
            #expect(plan(Self.target(.terminal, path: path), in: root) == "nothing", "\(path)")
        }
        #expect(plan(Self.target(.file, path: "project.yml"), in: root, isLocal: false) == "nothing")
        let unknown = CardContext(folder: "", isLocal: true)
        #expect(CardRows.openPlan(Self.target(.finder), context: unknown) == .nothing)
        #expect(plan(Self.target(.UNRECOGNIZED(9), path: "project.yml"), in: root) == "nothing")
    }

    @Test func aPageOfThisMacOpensAtOnceAndAnyOtherAsksFirst() throws {
        let root = try worksite()
        defer { try? FileManager.default.removeItem(at: root) }

        for page in ["http://localhost:5173", "http://127.0.0.1:8080/x", "http://[::1]:3000", "http://app.localhost"] {
            #expect(plan(Self.target(.url, url: page), in: root) == "page \(page)")
        }
        for page in ["https://github.com/hubloo/hubloo/pull/412", "http://127.0.0.1.example.com", "http://10.0.0.2"] {
            #expect(plan(Self.target(.url, url: page), in: root) == "confirm \(page)")
        }
        for page in ["javascript:alert(1)", "file:///etc/hosts", "https://user:pass@example.com", "localhost:5173"] {
            #expect(plan(Self.target(.url, url: page), in: root) == "nothing", "\(page)")
        }
        #expect(plan(Self.target(.url, url: "http://localhost:5173"), in: root, isLocal: false) == "nothing")
    }

    @Test func aClickOnAnOpenCardSendsTheAgentNothing() async {
        let (model, _) = model()
        let entry = Self.entry(Self.opening)

        await model.perform(card: "card/target/9", on: entry)
        await model.perform(card: "card/target/0", on: entry)

        #expect(commands.cards.isEmpty, "opening is local to the app")
        #expect(model.cardState(entry.id) == CardRowState(), "the card stays as it was")
    }
}
