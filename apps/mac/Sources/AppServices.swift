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
/// which keeps its cache, its settings, its secrets and the key of the person in memory, and the
/// assets of its cards in a temporary folder it erases as it quits, and to the machines of the
/// settings reached through the network.
@MainActor @Observable
final class AppServices {
    /// Secrets are what the screens that read or write secrets need, built once the secret store is
    /// resolved, so none of them holds a store the app gave up.
    struct Secrets {
        let store: any SecretStore
        let gitHubLogin: GitHubLogin?
        /// keys is the key of the person, which signs for them on the machines of the network.
        let keys: any UserKey
        /// machineAccess adds machines with the key of the person and changes it on them.
        let machineAccess: MachineAccess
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
    /// machines keeps the store connected to the service of this Mac and to the machines of the
    /// settings reached through the network, and the key of the service of this Mac pinned in the
    /// defaults of the app.
    let machines: MachineConnections
    /// keyChange changes the key of the person on the machines, and goes on with a change under way
    /// once a machine it did not reach comes back.
    let keyChange = KeyChangeModel()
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

    /// The folder a scratch instance keeps the assets of its cards in, which it erases as it quits.
    @ObservationIgnored private let scratchAssetsFolder: URL?

    init(isScratch: Bool) {
        self.isScratch = isScratch
        let scratchAssetsFolder =
            isScratch
            ? FileManager.default.temporaryDirectory.appending(
                path: "hubloo-scratch-assets-\(UUID().uuidString)", directoryHint: .isDirectory) : nil
        self.scratchAssetsFolder = scratchAssetsFolder
        let store = Store(
            cache: DeferredCache {
                if isScratch { return try await SQLiteCache(keys: InMemoryCacheKeyStore()) }
                return try await SQLiteCache.inCachesDirectory()
            },
            // A scratch instance keeps the assets of its cards sealed with a key held in memory, never in
            // the caches of the app of the user nor with the key of its cache.
            assets: scratchAssetsFolder.map { AssetStore(directory: $0, keys: InMemoryCacheKeyStore()) }
                ?? (try? AssetStore.inCachesDirectory()))
        self.store = store
        restoring = Task { await store.restoreCache() }
        moduleActions = ModuleActions { action in
            try await store.runModuleAction(
                sessionID: action.sessionID, moduleID: action.moduleID, actionID: action.actionID)
        }
        settingsStore = isScratch ? KeyValueSettingsStore(store: MemoryKeyValueStore()) : KeyValueSettingsStore()
        settings = SettingsModel(store: settingsStore)
        machines = MachineConnections(store: store, settings: settings, defaults: isScratch ? nil : .standard)
        if isScratch {
            // A scratch instance starts on the window of a user who went through the onboarding.
            try? settings.update {
                $0.profile.firstName = "Scratch"
                $0.profile.onboarded = true
            }
        }
        notifications = NotificationController(store: store, navigation: navigation, settings: settings)
    }

    /// Erases the assets a scratch instance kept, which the key it held in memory no longer opens once
    /// it quits.
    func removeScratchAssets() {
        guard let scratchAssetsFolder else { return }
        try? FileManager.default.removeItem(at: scratchAssetsFolder)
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

    /// isLoaded tells whether the store follows a machine and every machine it follows loaded its
    /// sessions, or is out of reach.
    private var isLoaded: Bool {
        machines.hasLoaded
    }

    /// focus is the session the user looks at, while the window is in front.
    var focus: any SessionFocus { navigation }

    /// prepare chooses the secret store and the keychain of the key of the person, then builds what
    /// depends on them: the iCloud Keychain, in the keychain group of the team that signed the app,
    /// or, for an app signed without its keychain entitlement as every ad hoc build is, the login
    /// keychain of this Mac, or memory when no keychain takes writes (KeychainSecretStore.chosen). The
    /// probes of the keychains block, so they run off the main actor.
    func prepare() async {
        guard secrets == nil else { return }
        if isScratch {
            let keys = InMemoryUserKey()
            secrets = Secrets(
                store: InMemorySecretStore(), gitHubLogin: nil, keys: keys,
                machineAccess: MachineAccess(keys: keys, deviceName: Self.deviceName))
            return
        }
        let accessGroup = KeychainAccessGroup.shared(in: Bundle.main.infoDictionary)
        let (store, keys) = await Task.detached {
            (KeychainSecretStore.chosen(accessGroup: accessGroup), KeychainUserKey.chosen(accessGroup: accessGroup))
        }.value
        guard secrets == nil else { return }
        let gitHubLogin = Self.gitHubClientID.map { clientID in
            GitHubLogin(flow: GitHubDeviceFlow(clientID: clientID), secrets: store, settings: settingsStore)
        }
        secrets = Secrets(
            store: store, gitHubLogin: gitHubLogin, keys: keys,
            machineAccess: MachineAccess(keys: keys, deviceName: Self.deviceName))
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

    /// The name of this Mac, as the services of the machines it pairs with write it in their logs.
    private static let deviceName: @Sendable () -> String = {
        Host.current().localizedName ?? "Mac"
    }

    /// connectLocalMachine follows the service of this Mac, or the scratch service, asking again until
    /// it answers.
    func connectLocalMachine() async {
        await restoring.value
        await machines.connectLocal()
    }

    /// followMachines connects the machines of the settings reached through the network, once the
    /// cache is read, so they show what it held of them at once, and the key of the person is at hand,
    /// then follows their list, and goes on with a change of key under way as they come back, until
    /// the task that runs it is cancelled. It needs nothing of the service of this Mac: a remote
    /// machine connects whether this Mac runs its own or not.
    func followMachines() async {
        await restoring.value
        await prepare()
        guard let secrets else { return }
        let keys = secrets.keys
        async let following: Void = machines.follow { machineID, machine in
            .network(machine, id: machineID, keys: keys)
        }
        async let changing: Void = keyChange.follow(machines, access: secrets.machineAccess, settings: settings)
        _ = await (following, changing)
    }
}
