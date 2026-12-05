import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import NewSession

private let colony = Hubloo_V1_WorksiteOffer.with {
    $0.provider = "colony"
    $0.title = "Colony"
    $0.base = "main"
}

private func answer(branch: String = "feat/login", offers: [Hubloo_V1_WorksiteOffer] = [colony])
    -> Hubloo_V1_InspectFolderResponse
{
    .with {
        $0.path = "/Users/me/dev/api"
        $0.exists = true
        $0.isRepo = true
        $0.branch = branch
        $0.worksites = offers
    }
}

@MainActor @Suite struct NewSessionWorksiteTests {
    private func ready() -> NewSessionModel {
        let model = NewSessionModel()
        model.machineID = "mac"
        model.folder = "/Users/me/dev/api"
        model.text = "Passe l'auth en middleware"
        return model
    }

    @Test func showsTheWorksitesOfferedTheFirstChosen() {
        let model = ready()

        model.take(answer(), machineID: "mac", folder: "/Users/me/dev/api")

        #expect(model.worksites?.branch == "feat/login")
        #expect(model.worksites?.offers == [colony])
        #expect(model.worksite == "colony")
    }

    @Test func dropsTheAnswerOfAnotherFolder() {
        let model = ready()

        model.take(answer(), machineID: "mac", folder: "/Users/me/dev/web")
        model.take(answer(), machineID: "mini", folder: "/Users/me/dev/api")

        #expect(model.worksites == nil)
        #expect(model.worksite == nil)
    }

    @Test func forgetsTheWorksitesOnceTheFolderChanges() {
        let model = ready()
        model.take(answer(), machineID: "mac", folder: "/Users/me/dev/api")

        model.folder = "/Users/me/dev/web"

        #expect(model.worksites == nil)
        #expect(model.worksite == nil)
    }

    @Test func showsNothingWithoutAnOffer() {
        let model = ready()

        model.take(answer(offers: []), machineID: "mac", folder: "/Users/me/dev/api")

        #expect(model.worksites == nil)
    }

    @Test func keepsTheChoiceWhenTheSameAnswerComesAgain() {
        let model = ready()
        model.take(answer(), machineID: "mac", folder: "/Users/me/dev/api")
        model.worksite = ""

        model.take(answer(), machineID: "mac", folder: "/Users/me/dev/api")

        #expect(model.worksite == "")
    }

    @Test func resetsTheChoiceForTheNextSession() {
        let model = ready()
        model.take(answer(), machineID: "mac", folder: "/Users/me/dev/api")
        model.worksite = ""

        model.reset()

        #expect(model.worksites != nil, "the folder stays, and what its machine told of it")
        #expect(model.worksite == "colony")
    }

    @Test func asksTheMachineForTheWorksitesOfTheFolder() async {
        let transport = FakeTransport()
        answersMachine(transport)
        transport.on("GET", "/v1/folders/inspect", answer: answer())
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()

        await model.askWorksites(in: store)

        #expect(model.worksite == "colony")
        #expect(
            transport.requests.contains { $0.path == "/v1/folders/inspect?path=/Users/me/dev/api&worksites=true" })
        await store.disconnect(machine: "mac")
    }

    @Test func sendsTheWorksiteChosen() async throws {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()
        model.take(answer(), machineID: "mac", folder: "/Users/me/dev/api")
        model.worksite = ""

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys())

        let request = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(transport.requests.last).body)
        #expect(request.settings.hasWorksite)
        #expect(request.settings.worksite == "", "the folder itself")
        await store.disconnect(machine: "mac")
    }

    @Test func leavesTheWorksiteToTheMachineWithoutAnAnswer() async throws {
        let transport = FakeTransport()
        transport.on("POST", "/v1/sessions", answer: Hubloo_V1_CreateSessionResponse.with { $0.session.id = "ses_1" })
        answersMachine(transport)
        let store = await Store.connected(machine: "mac", transport: transport, local: true)
        let model = ready()

        await model.send(
            in: store, settings: AppSettings(), builder: SessionSettingsBuilder(secrets: InMemorySecretStore()),
            pins: NoPinnedKeys())

        let request = try Hubloo_V1_CreateSessionRequest(serializedBytes: try #require(transport.requests.last).body)
        #expect(!request.settings.hasWorksite)
        await store.disconnect(machine: "mac")
    }
}

@Suite struct FolderWorksitesTests {
    private func worksites(branch: String = "feat/login", base: String = "main") -> FolderWorksites {
        var offer = colony
        offer.base = base
        return FolderWorksites(machineID: "mac", folder: "/repo", branch: branch, offers: [offer])
    }

    @Test func namesTheBranchTheAgentWillWorkOn() {
        #expect(worksites().title(of: "colony") == "New branch")
        #expect(worksites().title(of: "") == "feat/login")
        #expect(worksites(branch: "").title(of: "") == "This folder", "a detached HEAD")
    }

    @Test func listsTheWorksitesThenTheFolder() {
        let entries = worksites().entries

        #expect(entries.map(\.id) == ["colony", ""])
        #expect(entries.map(\.title) == ["New branch from main", "feat/login"])
        #expect(
            entries.map(\.detail) == [
                "In a Colony environment, apart from your folder",
                "The current branch of the folder, with your changes",
            ])
    }

    @Test func saysANewBranchWithoutItsBaseWhenUnknown() {
        #expect(worksites(base: "").entries.first?.title == "New branch")
    }

    @Test func saysTheFolderAsItStandsOnADetachedHead() {
        let folder = worksites(branch: "").entries.last

        #expect(folder?.title == "This folder")
        #expect(folder?.detail == "Its current commit, with your changes")
    }
}
