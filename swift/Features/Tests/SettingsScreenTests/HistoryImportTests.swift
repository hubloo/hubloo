import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import SettingsScreen

private func progress(running: Bool, done: Int32 = 4, total: Int32 = 10, failed: Int32 = 0, error: String = "")
    -> Hubloo_V1_ImportProgress
{
    .with {
        $0.running = running
        $0.done = done
        $0.total = total
        $0.failed = failed
        $0.error = error
    }
}

@Suite struct ImportLineTests {
    @Test func showsTheProgressWhileTheImportRuns() {
        #expect(
            ImportLine.of(progress(running: true, failed: 1))
                == ImportLine(status: .working, done: 4, total: 10, failed: 1))
    }

    @Test func showsNothingBeforeAnImportOrAfterOneThatWentWell() {
        #expect(ImportLine.of(nil) == nil)
        #expect(ImportLine.of(progress(running: false, done: 10)) == nil)
    }

    @Test func showsTheFailuresOfAnImportThatEnded() {
        #expect(ImportLine.of(progress(running: false, done: 10, failed: 2))?.status == .done)
        #expect(ImportLine.of(progress(running: false, error: "HISTORY_UNREADABLE"))?.status == .failed)
    }

    @Test func showsNothingOfAnImportStoppedOnPurpose() {
        #expect(ImportLine.of(progress(running: false, failed: 2, error: "CANCELLED")) == nil)
        #expect(ImportLine.of(progress(running: false, error: "IMPORTER_CLOSED")) == nil)
    }
}

@MainActor @Suite struct HistoryImportModelTests {
    let transport = FakeTransport()

    @Test func loadsTheOptionsOfAMachine() async {
        transport.on(
            "GET", "/v1/history/settings",
            answer: Hubloo_V1_GetImportSettingsResponse.with { $0.settings.autoImport = true })
        transport.on(
            "GET", "/v1/history/progress",
            answer: Hubloo_V1_GetImportProgressResponse.with { $0.progress = progress(running: false, failed: 1) })
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = HistoryImportModel()

        await model.load("mac", in: store)

        #expect(store.importSettings(of: "mac")?.autoImport == true)
        #expect(model.line(of: "mac", in: store)?.failed == 1)
        #expect(model.failures.isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func remembersAReadThatFailedUntilOneWorks() async {
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = HistoryImportModel()

        await model.load("mac", in: store)
        #expect(model.failures["mac"] == .read)

        transport.on("GET", "/v1/history/settings", answer: Hubloo_V1_GetImportSettingsResponse())
        transport.on("GET", "/v1/history/progress", answer: Hubloo_V1_GetImportProgressResponse())
        await model.load("mac", in: store)
        #expect(model.failures["mac"] == nil)
        await store.disconnect(machine: "mac")
    }

    @Test func sendsEachOptionAlone() async throws {
        transport.on("PATCH", "/v1/history/settings") { request in
            let sent = try Hubloo_V1_UpdateImportSettingsRequest(serializedBytes: request.body)
            return Hubloo_V1_UpdateImportSettingsResponse.with {
                $0.settings.autoImport = sent.hasAutoImport ? sent.autoImport : true
                $0.settings.importExisting = sent.hasImportExisting && sent.importExisting
            }
        }
        transport.on("GET", "/v1/history/progress", answer: Hubloo_V1_GetImportProgressResponse())
        transport.on("GET", "/v1/history/settings", answer: Hubloo_V1_GetImportSettingsResponse())
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = HistoryImportModel()

        await model.setAutoImport(false, on: "mac", in: store)
        #expect(store.importSettings(of: "mac")?.autoImport == false)
        await model.setImportExisting(true, on: "mac", in: store)
        #expect(store.importSettings(of: "mac")?.importExisting == true)

        let sent = try transport.requests.filter { $0.method == "PATCH" }.map {
            try Hubloo_V1_UpdateImportSettingsRequest(serializedBytes: $0.body)
        }
        #expect(sent.map(\.hasAutoImport) == [true, false])
        #expect(sent.map(\.hasImportExisting) == [false, true])
        #expect(model.failures.isEmpty)
        await store.disconnect(machine: "mac")
    }

    @Test func remembersAChangeThatFailed() async {
        let store = await Store.connected(machine: "mac", transport: transport)
        let model = HistoryImportModel()

        await model.setAutoImport(false, on: "mac", in: store)

        #expect(model.failures["mac"] == .change)
        #expect(ImportFailure.change.message.isEmpty == false)
        await store.disconnect(machine: "mac")
    }
}
