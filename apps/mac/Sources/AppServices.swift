import Composer
import FeatureCore
import Foundation
import Kit
import ModuleViews
import Notifications
import Observation

/// AppServices holds what the windows share, created once for the app by its delegate: the store of
/// the sessions, the settings, the secrets, the navigation, which is the SessionFocus of the app, the
/// actions of the views of the modules, and the notifications of the sessions.
/// It connects the store to the service of this Mac.
@MainActor @Observable
final class AppServices {
    /// Secrets are what the screens that read or write secrets need, built once the secret store is
    /// resolved, so none of them holds a store the app gave up.
    struct Secrets {
        let store: any SecretStore
        let gitHubLogin: GitHubLogin?
    }

    let store: Store
    /// The messages written while an agent works, waiting for its turn to end, for every session.
    let outbox = ComposerOutbox()
    let navigation = Navigation()
    /// moduleActions runs the buttons of the views of the modules through the store.
    let moduleActions: ModuleActions
    let settings: SettingsModel
    /// notifications sends the notifications of the sessions of store.
    @ObservationIgnored let notifications: NotificationController
    /// secrets is nil until prepare() has chosen the secret store.
    private(set) var secrets: Secrets?

    @ObservationIgnored private let settingsStore: KeyValueSettingsStore

    init() {
        let store = Store()
        self.store = store
        moduleActions = ModuleActions { action in
            try await store.runModuleAction(
                sessionID: action.sessionID, moduleID: action.moduleID, actionID: action.actionID)
        }
        settingsStore = KeyValueSettingsStore()
        settings = SettingsModel(store: settingsStore)
        notifications = NotificationController(store: store, navigation: navigation, settings: settings)
    }

    /// open opens the session a hubloo:// link names, when the store holds it; any other link only
    /// brings the window to the front.
    func open(_ url: URL) {
        guard let sessionID = SessionLink.sessionID(from: url, isKnown: { store.session($0) != nil }) else { return }
        navigation.open(sessionID)
    }

    /// focus is the session the user looks at, while the window is in front.
    var focus: any SessionFocus { navigation }

    /// prepare chooses the secret store, then builds what depends on it. The keychain refuses an app
    /// signed without its entitlement: the secrets are then kept in memory for this launch, so a
    /// session can still start.
    func prepare() async {
        guard secrets == nil else { return }
        let keychain = KeychainSecretStore()
        let store: any SecretStore
        do {
            _ = try await keychain.secret(.anthropicAPIKey)
            store = keychain
        } catch SecretStoreError.keychain(errSecMissingEntitlement) {
            store = InMemorySecretStore()
        } catch {
            store = keychain
        }
        let gitHubLogin = Self.gitHubClientID.map { clientID in
            GitHubLogin(flow: GitHubDeviceFlow(clientID: clientID), secrets: store, settings: settingsStore)
        }
        secrets = Secrets(store: store, gitHubLogin: gitHubLogin)
    }

    /// The client id of the GitHub App, from the Info.plist; without one, the app cannot log in to
    /// GitHub and offers no button for it.
    private static var gitHubClientID: String? {
        let clientID = Bundle.main.object(forInfoDictionaryKey: "HublooGitHubClientID") as? String
        return clientID?.isEmpty == false ? clientID : nil
    }

    /// connectLocalMachine follows the service of this Mac, asking again until it answers.
    func connectLocalMachine() async {
        let client = ServiceClient(transport: UnixSocketTransport.localMachine)
        while !Task.isCancelled {
            if let machine = try? await client.machine() {
                await store.connect(
                    machine: machine.id, client: client, transport: UnixSocketStreamTransport.localMachine)
                return
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }
}
