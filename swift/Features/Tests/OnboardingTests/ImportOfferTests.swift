import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import Onboarding

private func machine(_ id: String, _ name: String, versions: [String] = ["v1"]) -> Hubloo_V1_Machine {
    .with {
        $0.id = id
        $0.name = name
        $0.apiVersions = versions
    }
}

private func onboarded(_ machines: [MachineEntry] = []) -> AppSettings {
    var settings = AppSettings()
    settings.profile.onboarded = true
    settings.machines = machines
    return settings
}

@Suite struct OfferedMachineTests {
    private let info = ["b": machine("b", "Mac mini"), "a": machine("a", "MacBook")]

    @Test func offersThisMacOnceConnected() {
        #expect(
            OfferedMachine.next(settings: onboarded(), info: info, localMachineID: "a") { _ in true }
                == OfferedMachine(id: "a", name: "MacBook"))
        let entries = [
            MachineEntry(id: "a", name: "MacBook", transport: .localSocket(path: "/s"), importOffered: true)
        ]
        #expect(OfferedMachine.next(settings: onboarded(entries), info: info, localMachineID: "a") { _ in true } == nil)
    }

    @Test func neverOffersAMachineReachedThroughTheNetwork() {
        // The history of the terminal is imported on the Mac of the app alone.
        let remote = MachineEntry(
            id: "b", name: "Mac mini",
            transport: .network(NetworkMachine(address: "https://b:7443", mode: .mtls, serverKeyID: "k", userID: "u")))
        let entries = [
            remote, MachineEntry(id: "a", name: "MacBook", transport: .localSocket(path: "/s"), importOffered: true),
        ]
        #expect(OfferedMachine.next(settings: onboarded(entries), info: info, localMachineID: "a") { _ in true } == nil)
        let alone = onboarded([remote])
        #expect(OfferedMachine.next(settings: alone, info: info, localMachineID: nil) { _ in true } == nil)
    }

    @Test func offersAMachineAddedWithoutTheOffer() {
        let entries = [MachineEntry(id: "a", name: "MacBook", transport: .localSocket(path: "/s"))]
        #expect(
            OfferedMachine.next(
                settings: onboarded(entries), info: ["a": machine("a", "MacBook")], localMachineID: "a"
            ) { _ in true }?.id == "a")
    }

    @Test func skipsAServiceThatDoesNotSpeakTheAPI() {
        let info = ["a": machine("a", "MacBook", versions: ["v0"])]
        #expect(OfferedMachine.next(settings: onboarded(), info: info, localMachineID: "a") { _ in true } == nil)
    }

    @Test func waitsForTheOnboardingAndTheConnection() {
        #expect(OfferedMachine.next(settings: AppSettings(), info: info, localMachineID: "a") { _ in true } == nil)
        #expect(OfferedMachine.next(settings: onboarded(), info: info, localMachineID: "a") { $0 == "a" }?.id == "a")
        #expect(OfferedMachine.next(settings: onboarded(), info: info, localMachineID: "a") { _ in false } == nil)
        #expect(OfferedMachine.next(settings: onboarded(), info: [:], localMachineID: "a") { _ in true } == nil)
    }
}

@MainActor @Suite struct ImportOfferModelTests {
    let transport = FakeTransport()
    let offered = OfferedMachine(id: "mac", name: "MacBook")

    private func answerTheChange() {
        transport.on("PATCH", "/v1/history/settings") { request in
            let sent = try Hubloo_V1_UpdateImportSettingsRequest(serializedBytes: request.body)
            return Hubloo_V1_UpdateImportSettingsResponse.with {
                $0.settings.importExisting = sent.importExisting
                $0.settings.autoImport = sent.autoImport
            }
        }
        transport.on("GET", "/v1/history/progress", answer: Hubloo_V1_GetImportProgressResponse())
        transport.on("GET", "/v1/history/settings", answer: Hubloo_V1_GetImportSettingsResponse())
    }

    @Test func sendsTheChoiceAndAddsTheMachine() async throws {
        answerTheChange()
        let store = await Store.connected(machine: "mac", transport: transport)
        let settings = PreviewFixtures.settingsModel()
        let model = ImportOfferModel()
        model.autoImport = false

        let accepted = await model.accept(for: offered, socketPath: "/tmp/hubloo.sock", in: store, settings: settings)

        #expect(accepted)
        let request = try #require(transport.requests.first { $0.method == "PATCH" })
        let sent = try Hubloo_V1_UpdateImportSettingsRequest(serializedBytes: request.body)
        #expect(sent.hasImportExisting && sent.importExisting)
        #expect(sent.hasAutoImport && !sent.autoImport)
        #expect(
            settings.settings.machines == [
                MachineEntry(
                    id: "mac", name: "MacBook", transport: .localSocket(path: "/tmp/hubloo.sock"), importOffered: true)
            ])
        #expect(store.importSettings(of: "mac")?.importExisting == true)
        await store.disconnect(machine: "mac")
    }

    @Test func marksAMachineAlreadyAdded() async throws {
        answerTheChange()
        let store = await Store.connected(machine: "mac", transport: transport)
        let settings = PreviewFixtures.settingsModel()
        try settings.update {
            $0.machines = [MachineEntry(id: "mac", name: "Studio", transport: .localSocket(path: "/other.sock"))]
        }

        await ImportOfferModel().accept(for: offered, socketPath: "/tmp/hubloo.sock", in: store, settings: settings)

        #expect(settings.settings.machines.map(\.importOffered) == [true])
        #expect(settings.settings.machines.first?.name == "Studio")
        await store.disconnect(machine: "mac")
    }

    @Test func letsTheUserGoOnWhenTheServiceRefuses() async {
        let store = await Store.connected(machine: "mac", transport: transport)
        let settings = PreviewFixtures.settingsModel()
        let model = ImportOfferModel()

        let accepted = await model.accept(for: offered, socketPath: "/tmp/hubloo.sock", in: store, settings: settings)

        #expect(!accepted)
        #expect(model.failed)
        #expect(!model.isSending)
        #expect(settings.settings.machines.isEmpty)

        model.later(for: offered, socketPath: "/tmp/hubloo.sock", settings: settings)

        #expect(settings.settings.machines.map(\.importOffered) == [true])
        #expect(transport.requests.filter { $0.method == "PATCH" }.count == 1)
        await store.disconnect(machine: "mac")
    }

    @Test func goesOnLaterWithoutAskingTheService() {
        let settings = PreviewFixtures.settingsModel()

        ImportOfferModel().later(for: offered, socketPath: "/tmp/hubloo.sock", settings: settings)

        #expect(settings.settings.machines.map(\.id) == ["mac"])
        #expect(transport.requests.isEmpty)
        #expect(
            OfferedMachine.next(
                settings: settings.settings, info: ["mac": machine("mac", "MacBook")], localMachineID: "mac"
            ) { _ in true } == nil)
    }
}
