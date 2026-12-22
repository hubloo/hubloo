import AppKit
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import SwiftUI
import Testing

@testable import Tasks

private func folder(_ name: String, remote: String = "") -> Hubloo_V1_TaskFolder {
    .with {
        $0.name = name
        $0.path = "/work/\(name)"
        $0.remote = remote
    }
}

private let listed = [folder("mobile-app"), folder("api"), folder("device")]

/// What a task that touches no folder is asked, and what it is not.
@Suite struct FolderStepTests {
    private let tree = TaskTree([
        task("share"), task("dev", under: "share"), task("routes", under: "dev"),
        task("ride", folders: ["api"]), task("link", under: "ride"), task("cut", under: "ride"),
        task("screen", under: "cut"),
        task("wide", folders: ["api", "mobile-app"]), task("page", under: "wide"),
        task("parent"), task("child", under: "parent", folders: ["api"]),
    ])

    private func step(_ id: String) throws -> FolderStep {
        FolderStep(for: try #require(tree.task(id)), in: tree, folders: listed)
    }

    @Test func aTaskThatTouchesAFolderIsNeverAsked() throws {
        #expect(try step("ride") == .ready)
        #expect(try step("parent") == .ready, "the one of a sub-task is its own too")
    }

    @Test func aTaskWithoutAFolderIsAskedForSeveral() throws {
        #expect(try step("share") == .ask(FolderQuestion(taskID: "share", isSingle: false, folders: listed)))
        #expect(
            try step("dev") == .ask(FolderQuestion(taskID: "dev", isSingle: false, folders: listed)),
            "a sub-task that holds some takes several")
    }

    @Test func aSubtaskTakesTheOnlyFolderOfTheTaskAboveIt() throws {
        #expect(try step("link") == .take(folder("api")))
        #expect(try step("page") == .ask(FolderQuestion(taskID: "page", isSingle: true, folders: listed)))
        #expect(try step("routes") == .ask(FolderQuestion(taskID: "routes", isSingle: true, folders: listed)))
        #expect(try step("cut") == .ask(FolderQuestion(taskID: "cut", isSingle: false, folders: listed)))
    }

    @Test func aTaskKeepsTheFoldersTickedInTheirOrder() {
        var question = FolderQuestion(taskID: "share", isSingle: false, folders: listed)
        #expect(question.chosen.isEmpty, "nothing is ticked for the user")
        question.toggle("/work/api")
        question.toggle("/work/mobile-app")
        question.toggle("/work/gone")
        #expect(question.chosen.map(\.name) == ["api", "mobile-app"])
        question.toggle("/work/api")
        #expect(question.chosen.map(\.name) == ["mobile-app"])
    }

    @Test func aSubtaskTakesOneFolderInPlaceOfAnother() {
        var question = FolderQuestion(taskID: "page", isSingle: true, folders: listed)
        question.toggle("/work/api")
        question.toggle("/work/mobile-app")
        #expect(question.chosen.map(\.name) == ["mobile-app"])
        question.pick("/elsewhere/docs/")
        #expect(question.chosen.map(\.path) == ["/elsewhere/docs"])
    }

    @Test func aFolderPickedOnTheDiskIsTicked() {
        var question = FolderQuestion(taskID: "share", isSingle: false, folders: listed)
        question.pick("/elsewhere/docs/")
        question.pick("/work/api")
        question.pick("/work/api/")
        #expect(question.folders.map(\.name) == ["mobile-app", "api", "device", "docs"])
        #expect(question.chosen.map(\.name) == ["docs", "api"], "one the list holds is ticked there, and stays so")
        #expect(question.picked == ["/elsewhere/docs"])
    }
}

/// The way from what the user asked to where it opens, by the folders written on the task.
@MainActor @Suite struct FolderGateTests {
    private let transport = FakeTransport()
    private let settings = PreviewFixtures.settingsModel()
    private let navigation = Navigation()
    private let gate = FolderGate()

    /// The desk of a service holding tasks, whose changes it takes unless refuses, for a user of the
    /// folders listed.
    private func desk(_ tasks: [Hubloo_V1_Task], refuses: Bool = false) async -> FolderDesk {
        transport.on(
            "GET", "/v1/spaces", answer: Hubloo_V1_ListSpacesResponse.with { $0.spaces = [.with { $0.id = "spc_1" }] })
        transport.on("GET", "/v1/spaces/spc_1/tasks", answer: Hubloo_V1_ListTasksResponse.with { $0.tasks = tasks })
        for held in tasks {
            transport.on("PATCH", "/v1/tasks/\(held.id)") { request in
                if refuses { throw FakeTransport.Failure(status: 500, code: "INTERNAL") }
                let change = try Hubloo_V1_UpdateTaskRequest(serializedBytes: request.body)
                return Hubloo_V1_UpdateTaskResponse.with {
                    $0.task = held
                    $0.task.folders = change.folders.folders
                }
            }
        }
        try? settings.update {
            $0.folders = FolderList(
                folders: listed.map { Folder(id: $0.name, name: $0.name, paths: ["mac": $0.path], created: .now) })
        }
        let store = await Store.connected(machine: "mac", transport: transport)
        store.followTasks(of: "mac")
        await eventually("the tasks") { store.tasks.tree(of: "spc_1") != nil }
        navigation.tasks.isShown = true
        navigation.tasks.openSpace("spc_1")
        return FolderDesk(store: store, settings: settings, place: navigation.tasks)
    }

    /// Asks for a new chat of the task id, as its page does.
    private func ask(_ id: String, at desk: FolderDesk) throws {
        let tree = try #require(desk.store.tasks.tree(of: "spc_1"))
        gate.pass(try #require(tree.task(id)), in: tree, desk: desk) { [navigation] in
            navigation.startNewChat(of: id, in: desk.store.tasks)
        }
    }

    private func written() throws -> [[Hubloo_V1_TaskFolder]] {
        try transport.requests.filter { $0.method == "PATCH" }.map {
            try Hubloo_V1_UpdateTaskRequest(serializedBytes: $0.body).folders.folders
        }
    }

    @Test func aTaskWithItsFoldersOpensAtOnce() async throws {
        let desk = await desk([task("ride", folders: ["api"])])
        try ask("ride", at: desk)
        #expect(gate.question == nil)
        #expect(navigation.newSessionTask?.folder == "/work/api")
        #expect(try written().isEmpty)
    }

    @Test func theChatWaitsForTheFoldersThenOpensInTheFirst() async throws {
        let desk = await desk([task("share")])
        try ask("share", at: desk)
        #expect(gate.question?.folders.map(\.name) == ["mobile-app", "api", "device"])
        #expect(navigation.newSessionTask == nil)
        #expect(navigation.tasks.isShown, "the page stays under the sheet")

        gate.question?.toggle("/work/api")
        gate.question?.toggle("/work/mobile-app")
        gate.accept()
        #expect(gate.question == nil)
        await gate.closed(desk: desk)?.value

        #expect(try written() == [[folder("api"), folder("mobile-app")]])
        #expect(navigation.newSessionTask == TaskChat.new(of: "share", in: desk.store.tasks))
        #expect(navigation.newSessionTask?.folder == "/work/api")
        #expect(!navigation.tasks.isShown)
    }

    @Test func aCancelOpensAndWritesNothing() async throws {
        let desk = await desk([task("share")])
        try ask("share", at: desk)
        gate.question?.toggle("/work/api")
        gate.question = nil
        #expect(gate.closed(desk: desk) == nil)
        #expect(try written().isEmpty)
        #expect(navigation.newSessionTask == nil)
        #expect(navigation.tasks.isShown)
    }

    @Test func aRefusalIsToldAndOpensNothing() async throws {
        let desk = await desk([task("share")], refuses: true)
        try ask("share", at: desk)
        gate.question?.toggle("/work/api")
        gate.accept()
        await gate.closed(desk: desk)?.value
        #expect(navigation.tasks.failure == "The folders could not be changed")
        #expect(navigation.newSessionTask == nil)
        #expect(navigation.tasks.isShown)
    }

    @Test func aSubtaskTakesTheFolderAboveItWithoutASheet() async throws {
        let desk = await desk([task("ride", folders: ["api"]), task("link", under: "ride")])
        try ask("link", at: desk)
        try ask("link", at: desk)
        #expect(gate.question == nil, "a second press before the folder is written asks for nothing more")
        await eventually("the chat") { navigation.newSessionTask != nil }
        #expect(navigation.newSessionTask?.folder == "/work/api")
        #expect(try written() == [[folder("api")]])
    }

    @Test func aFolderPickedOnTheDiskJoinsTheListOfTheUserWithItsRepository() async throws {
        let desk = await desk([task("share")])
        transport.on(
            "GET", "/v1/folders/inspect",
            answer: Hubloo_V1_InspectFolderResponse.with {
                $0.path = "/work/docs"
                $0.remote = "github.com/acme/docs"
                $0.exists = true
            })
        try ask("share", at: desk)
        gate.question?.pick("/work/docs/")
        gate.accept()
        await gate.closed(desk: desk)?.value
        #expect(try written() == [[folder("docs", remote: "github.com/acme/docs")]])
        #expect(settings.settings.folders.folders.map(\.name) == ["docs", "mobile-app", "api", "device"])
    }

    @Test func returnContinuesOnceAFolderIsTicked() async throws {
        let desk = await desk([task("share")])
        try ask("share", at: desk)
        let sheet = SheetHost(gate)
        try await sheet.press("\r", code: 0x24)
        #expect(gate.question != nil, "nothing is ticked: the sheet blocks")
        gate.question?.toggle("/work/api")
        try await sheet.press("\r", code: 0x24)
        await eventually("the sheet to close") { gate.question == nil }
        await gate.closed(desk: desk)?.value
        #expect(navigation.newSessionTask?.folder == "/work/api")
    }
}

/// SheetHost shows the sheet of a gate in a window off every screen, never ordered in, rather than as a
/// sheet, which AppKit would show.
@MainActor private final class SheetHost {
    private let window = KeyWindow(size: CGSize(width: 400, height: 400))
    private let host: NSView

    private final class KeyWindow: OffscreenWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    private struct Sheet: View {
        let gate: FolderGate

        var body: some View {
            if let question = gate.question { FolderSheet(question: question, gate: gate) }
        }
    }

    init(_ gate: FolderGate) {
        host = NSHostingView(rootView: Sheet(gate: gate))
        window.contentView = host
    }

    /// Lays the sheet out, then presses a key in its window, as the keyboard does.
    func press(_ characters: String, code: UInt16) async throws {
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        window.sendEvent(event)
    }
}
