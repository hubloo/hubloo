import FeatureCore
import FeatureTesting
import Foundation
import Kit
import Testing

@testable import SettingsScreen

private struct Refused: Error {}

/// PatientConnector shows a code, then waits for the user until the task that runs it is cancelled,
/// as GitHub does; it fails to disconnect.
private struct PatientConnector: GitHubConnector {
    let code = GitHubDeviceCode(userCode: "WXYZ-9876", verificationURI: URL(fileURLWithPath: "/device"))

    func start() async throws -> GitHubDeviceCode { code }

    func authorize() async throws -> String {
        try await Task.sleep(for: .seconds(3_600))
        return "octocat"
    }

    func disconnect() async throws { throw Refused() }
}

/// The device flow given up, and a disconnection GitHub refuses.
@MainActor @Suite struct GitHubConnectionFlowTests {
    @Test func givingUpTheDeviceFlowGoesBackToIdle() async {
        let settings = PreviewFixtures.settingsModel()
        let connector = PatientConnector()
        let model = GitHubConnectionModel(connector: connector)

        let connecting = Task { await model.connect(in: settings) }
        await eventually("the code to show") { model.phase == .waiting(connector.code) }
        #expect(model.phase == .waiting(connector.code))
        connecting.cancel()
        await connecting.value

        #expect(model.phase == .idle)
        #expect(settings.settings.integrations.gitHubLogin == nil)
    }

    @Test func aRefusedDisconnectionKeepsTheLogin() async throws {
        let settings = PreviewFixtures.settingsModel()
        try settings.update { $0.integrations.gitHubLogin = "octocat" }
        let model = GitHubConnectionModel(connector: PatientConnector())

        await model.disconnect(in: settings)

        #expect(model.phase == .failed)
        #expect(settings.settings.integrations.gitHubLogin == "octocat")
    }

}
