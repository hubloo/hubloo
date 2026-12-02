import FeatureCore
import Foundation
import Kit
import ModuleViews
import Notifications
import Observation
import os

/// AppServices holds what the windows share, created once for the app by its delegate: the store of
/// the sessions, the settings, the secrets, the navigation, which is the SessionFocus of the app, the
/// zoom of the interface, the actions of the views of the modules, and the notifications of the
/// sessions.
/// It connects the store to the service of this Mac, or to the scratch service of a scratch instance,
/// which keeps its cache, its settings and its secrets in memory.
@MainActor @Observable
final class AppServices {
    /// Secrets are what the screens that read or write secrets need, built once the secret store is
    /// resolved, so none of them holds a store the app gave up.
    struct Secrets {
        let store: any SecretStore
        let gitHubLogin: GitHubLogin?
    }

    let store: Store
    /// navigation keeps whether the inspector shows and the groups of chats in the defaults of the
    /// app, between launches.
    let navigation = Navigation(defaults: .standard)
    /// zoom keeps the zoom of the interface in the defaults of the app, between launches.
    let zoom = InterfaceZoom(defaults: .standard)
    /// moduleActions runs the buttons of the views of the modules through the store.
    let moduleActions: ModuleActions
    let settings: SettingsModel
    /// notifications sends the notifications of the sessions of store.
    @ObservationIgnored let notifications: NotificationController
    /// secrets is nil until prepare() has chosen the secret store.
    private(set) var secrets: Secrets?

    @ObservationIgnored private let settingsStore: KeyValueSettingsStore
    /// The reading of the cache into the store, which the connection to the service waits for.
    @ObservationIgnored private let restoring: Task<Void, Never>
    /// The session link received before the store held its session.
    @ObservationIgnored private var pendingLink: PendingSessionLink?
    /// Whether the app runs as a scratch instance (ScratchInstance), not as the app of the user.
    @ObservationIgnored private let isScratch: Bool

    init(isScratch: Bool) {
        self.isScratch = isScratch
        let store = Store(
            cache: DeferredCache {
                if isScratch { return try await SQLiteCache(keys: InMemoryCacheKeyStore()) }
                return try await SQLiteCache.inCachesDirectory()
            })
        self.store = store
        restoring = Task { await store.restoreCache() }
        moduleActions = ModuleActions { action in
            try await store.runModuleAction(
                sessionID: action.sessionID, moduleID: action.moduleID, actionID: action.actionID)
        }
        settingsStore = isScratch ? KeyValueSettingsStore(store: MemoryKeyValueStore()) : KeyValueSettingsStore()
        settings = SettingsModel(store: settingsStore)
        if isScratch {
            // A scratch instance starts on the window of a user who went through the onboarding.
            try? settings.update {
                $0.profile.firstName = "Scratch"
                $0.profile.onboarded = true
            }
        }
        notifications = NotificationController(store: store, navigation: navigation, settings: settings)
    }

    /// open opens the session a hubloo:// link names. A link that arrives before the store holds its
    /// session, as when a click on a notification launches the app, waits for the sessions to load.
    /// Any other link only brings the window to the front.
    func open(_ url: URL) {
        guard let sessionID = SessionLink.sessionID(from: url) else { return }
        let link = PendingSessionLink(sessionID: sessionID, deadline: .now + PendingSessionLink.timeout)
        pendingLink = link
        resolvePendingLink()
        // The link resolved at once, or another replaced it, has no deadline to wait for.
        guard pendingLink?.sessionID == link.sessionID, pendingLink?.deadline == link.deadline else { return }
        Task { [weak self] in
            try? await Task.sleep(until: link.deadline)
            guard self?.pendingLink?.deadline == link.deadline else { return }
            self?.resolvePendingLink()
        }
    }

    /// resolvePendingLink opens, drops or keeps the pending link, and follows the store while the
    /// link waits.
    private func resolvePendingLink() {
        guard let link = pendingLink else { return }
        switch link.resolve(isKnown: store.session(link.sessionID) != nil, isLoaded: isLoaded, now: .now) {
        case .open(let sessionID):
            pendingLink = nil
            navigation.open(sessionID)
        case .fetch(let sessionID):
            // The store reads an archived session on demand: the link is resolved again once it was
            // asked for, opened when it came, dropped otherwise.
            pendingLink?.asked = true
            Task { [weak self] in
                _ = try? await self?.store.fetchSession(sessionID)
                self?.resolvePendingLink()
            }
        case .drop:
            pendingLink = nil
        case .wait:
            withObservationTracking {
                _ = store.session(link.sessionID)
                _ = isLoaded
            } onChange: {
                Task { @MainActor [weak self] in self?.resolvePendingLink() }
            }
        }
    }

    /// isLoaded tells whether the store follows a machine and every machine it follows is live, its
    /// sessions loaded.
    private var isLoaded: Bool {
        !store.connectionStates.isEmpty && store.connectionStates.values.allSatisfy { $0 == .live }
    }

    /// focus is the session the user looks at, while the window is in front.
    var focus: any SessionFocus { navigation }

    /// prepare chooses the secret store, then builds what depends on it: the iCloud Keychain, in the
    /// keychain group of the team that signed the app, or, for an app signed without its keychain
    /// entitlement as every ad hoc build is, the login keychain of this Mac, or memory when no
    /// keychain takes writes (KeychainSecretStore.chosen). The probes of the keychains block, so they
    /// run off the main actor.
    func prepare() async {
        guard secrets == nil else { return }
        if isScratch {
            secrets = Secrets(store: InMemorySecretStore(), gitHubLogin: nil)
            return
        }
        let accessGroup = KeychainAccessGroup.shared(in: Bundle.main.infoDictionary)
        let store = await Task.detached { KeychainSecretStore.chosen(accessGroup: accessGroup) }.value
        guard secrets == nil else { return }
        let gitHubLogin = Self.gitHubClientID.map { clientID in
            GitHubLogin(flow: GitHubDeviceFlow(clientID: clientID), secrets: store, settings: settingsStore)
        }
        secrets = Secrets(store: store, gitHubLogin: gitHubLogin)
        if let gitHubLogin {
            Task {
                do {
                    try await gitHubLogin.restore()
                } catch {
                    Self.logger.error(
                        "could not read the GitHub account of the stored token: \(error, privacy: .public)")
                }
            }
        }
    }

    private static let logger = Logger(subsystem: "com.hubloo.app", category: "github")

    /// The client id of the OAuth App, from the Info.plist; without one, the app cannot log in to
    /// GitHub and the settings say this build is not configured for it.
    private static var gitHubClientID: String? {
        GitHubAppConfiguration.clientID(in: Bundle.main.infoDictionary)
    }

    /// connectLocalMachine follows the service of this Mac, or the scratch service, asking again until
    /// it answers.
    func connectLocalMachine() async {
        await restoring.value
        let client = ServiceClient(transport: UnixSocketTransport.localMachine)
        while !Task.isCancelled {
            if let machine = try? await client.machine() {
                // The app follows the service of this Mac alone: a machine the cache brought back
                // under another id has no service left to answer for its sessions.
                await store.forgetMachines(except: [machine.id])
                await store.connect(
                    machine: machine.id, client: client, transport: UnixSocketStreamTransport.localMachine)
                return
            }
            try? await SystemClock.sleep(.seconds(2))
        }
    }
}
