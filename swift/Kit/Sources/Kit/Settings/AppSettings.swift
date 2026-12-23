import Foundation

/// AppSettings holds every setting of the user. It lives in the app only, synced across the devices of
/// the user by iCloud. It holds no secret: the API key, the tokens, the values of the environment
/// variables and the settings.json of Claude Code live in a SecretStore.
public struct AppSettings: Codable, Sendable, Equatable {
    /// schemaVersion is the version of the stored shape of the settings. It goes up when a stored field
    /// changes meaning or shape, together with a migration step in SettingsCodec.
    public static let schemaVersion = 1

    public var profile = Profile()
    public var claude = ClaudeSettings()
    public var sessions = SessionDefaults()
    public var appearance = Appearance()
    public var machines: [MachineEntry] = []
    /// unreadableMachines keeps the machines this version cannot read, such as those a newer app reaches
    /// through a transport it does not know, so writing the machines never deletes them.
    var unreadableMachines: [UnreadableMachine] = []
    public var order = ManualOrder()
    public var integrations = Integrations()
    public var folders = FolderList()

    public init() {}
}

/// Profile is who the user is in the app: a first name and the color of their avatar.
public struct Profile: Codable, Sendable, Equatable {
    public var firstName = ""
    /// backgroundColorID names one of the colors of the avatars in the design system, such as orange or
    /// blue.
    public var backgroundColorID = "orange"
    /// onboarded tells that the user went through the onboarding, on any device: the app shows it
    /// once, whatever the first name holds.
    public var onboarded = false

    public init() {}
}

/// ClaudeSettings overrides the configuration of Claude Code on every machine, for the sessions the app
/// starts.
public struct ClaudeSettings: Codable, Sendable, Equatable {
    /// baseURL is sent as ANTHROPIC_BASE_URL; empty keeps the one of the machine.
    public var baseURL = ""
    /// environmentNames are the names of the variables added to the environment of the agent, in
    /// order. Their values may be keys, so they live in the SecretStore (SecretKey.environment).
    public var environmentNames: [String] = []
    public var code = ClaudeCodeSettings()

    public init() {}
}

/// ClaudeCodeSettings overrides the settings of Claude Code. The settings.json the user writes by hand
/// may hold keys, so it lives in the SecretStore (SecretKey.claudeSettingsJSON).
public struct ClaudeCodeSettings: Codable, Sendable, Equatable {
    public var autoMemory = true

    public init() {}
}

/// SessionDefaults are the values every new session starts with.
public struct SessionDefaults: Codable, Sendable, Equatable {
    /// model is a model the machine offers, such as claude-opus-5-5; empty for its default.
    public var model = ""
    /// effort is nil for the default of the machine.
    public var effort: Effort?
    public var permissionMode = PermissionMode.auto
    public var archiveOnMerge = true
    public var notifyWhenWaiting = true
    public var soundAtEnd = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case model, effort, permissionMode, archiveOnMerge, notifyWhenWaiting, soundAtEnd
    }

    /// init(from:) reads an effort it does not know, written by a newer app, as the default of the
    /// machine.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SessionDefaults()
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? defaults.model
        effort = try container.decodeIfPresent(String.self, forKey: .effort).flatMap(Effort.init(rawValue:))
        permissionMode =
            try container.decodeIfPresent(PermissionMode.self, forKey: .permissionMode) ?? defaults.permissionMode
        archiveOnMerge = try container.decodeIfPresent(Bool.self, forKey: .archiveOnMerge) ?? defaults.archiveOnMerge
        notifyWhenWaiting =
            try container.decodeIfPresent(Bool.self, forKey: .notifyWhenWaiting) ?? defaults.notifyWhenWaiting
        soundAtEnd = try container.decodeIfPresent(Bool.self, forKey: .soundAtEnd) ?? defaults.soundAtEnd
    }
}

/// LenientSetting is a setting with a fixed set of values that reads a value it does not know, written
/// by a newer app, as its fallback rather than failing the whole section.
public protocol LenientSetting: RawRepresentable<String>, Codable, Sendable, CaseIterable {
    /// fallback is the value read in place of an unknown one.
    static var fallback: Self { get }
}

extension LenientSetting {
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .fallback
    }
}

/// Effort is how hard the agent thinks.
public enum Effort: String, Codable, Sendable, CaseIterable {
    case low, medium, high, xhigh, max
}

/// PermissionMode is what the agent may do without asking. The raw values are those of Claude Code.
public enum PermissionMode: String, LenientSetting {
    case `default`
    case acceptEdits
    case plan
    case auto
    case bypassPermissions

    public static let fallback = PermissionMode.auto
}

/// Appearance is how the app looks.
public struct Appearance: Codable, Sendable, Equatable {
    public var theme = Theme.auto
    public var chatTextSize = TextSize.medium
    public var showActivityLine = true
    /// showToolsAndEdits keeps the work of the agent in the chat: its tools, the files it changes,
    /// its sub-agents and its messages to them. Off, the chat shows the conversation alone.
    public var showToolsAndEdits = true
    public var animations = true

    public init() {}

    /// Theme picks light, dark, or the setting of the system.
    public enum Theme: String, LenientSetting {
        case light, dark, auto

        public static let fallback = Theme.auto
    }

    /// TextSize is the size of the text of the chat.
    public enum TextSize: String, LenientSetting {
        case small, medium, large

        public static let fallback = TextSize.medium
    }
}

/// MachineEntry is a machine the sessions of the user may run on.
public struct MachineEntry: Codable, Sendable, Equatable, Identifiable {
    /// id is the identifier the machine gives itself.
    public var id: String
    public var name: String
    public var transport: MachineTransport
    /// importOffered tells whether the user was offered the import options of the machine, which
    /// happens once, when it is added; the options themselves are kept by its service.
    public var importOffered: Bool

    public init(id: String, name: String, transport: MachineTransport, importOffered: Bool = false) {
        self.id = id
        self.name = name
        self.transport = transport
        self.importOffered = importOffered
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, transport, importOffered
    }

    /// init(from:) reads a machine whose import options were never offered as one to offer them for.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        transport = try container.decode(MachineTransport.self, forKey: .transport)
        importOffered = try container.decodeIfPresent(Bool.self, forKey: .importOffered) ?? false
    }
}

/// UnreadableMachine is a machine this version cannot read, kept as JSON with its place in the list.
struct UnreadableMachine: Codable, Sendable, Equatable {
    /// position is its index among all the machines when it was read.
    var position: Int
    var json: String
}

/// MachineTransport is how the app reaches a machine. It is written as an object of one key, the name of
/// the case: an app that does not know the key reads the machine as unreadable and keeps it as it is.
public enum MachineTransport: Codable, Sendable, Equatable {
    /// localSocket is the Unix socket of a service on this device.
    case localSocket(path: String)
    /// network is the network listener of a service on another machine (docs/remote.md).
    case network(NetworkMachine)

    private enum CodingKeys: String, CodingKey {
        case localSocket, network
    }

    private enum LocalSocketKeys: String, CodingKey {
        case path
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: container.codingPath, debugDescription: "not one transport this app knows"))
        }
        switch key {
        case .localSocket:
            let socket = try container.nestedContainer(keyedBy: LocalSocketKeys.self, forKey: .localSocket)
            self = .localSocket(path: try socket.decode(String.self, forKey: .path))
        case .network:
            self = .network(try container.decode(NetworkMachine.self, forKey: .network))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .localSocket(let path):
            var socket = container.nestedContainer(keyedBy: LocalSocketKeys.self, forKey: .localSocket)
            try socket.encode(path, forKey: .path)
        case .network(let machine):
            try container.encode(machine, forKey: .network)
        }
    }
}

/// NetworkMachine is how the app reaches the network listener of a machine, as its pairing gave it. Its
/// mode and its gate read strictly: a machine a newer app reaches in a way this one does not know is
/// unreadable, and kept as it is, rather than reached the wrong way.
public struct NetworkMachine: Codable, Sendable, Equatable {
    /// address is the URL of the listener: https://100.96.140.41:7443, https://hubloo.example.com.
    public var address: String
    /// mode is how the listener is reached: directly in mutual TLS, or through Cloudflare.
    public var mode: NetworkMode
    /// serverKeyID is the key id of the signing key of the service, pinned at pairing.
    public var serverKeyID: String
    /// userID is the person the key of the user is paired with on the machine, which a new key proves
    /// it belongs to.
    public var userID: String
    /// gate is what stands in front of the machine; its secrets, if any, live in the keychain.
    public var gate: MachineGate

    public init(address: String, mode: NetworkMode, serverKeyID: String, userID: String, gate: MachineGate = .open) {
        self.address = address
        self.mode = mode
        self.serverKeyID = serverKeyID
        self.userID = userID
        self.gate = gate
    }
}

/// NetworkMode is how the network listener of a machine is reached.
public enum NetworkMode: String, Codable, Sendable, CaseIterable {
    /// mtls is mutual TLS, directly to the service: the app pins the key of the service and presents
    /// a certificate of the key of the person.
    case mtls
    /// cloudflare is through Cloudflare, which terminates TLS in front of the service: the TLS of the
    /// system.
    case cloudflare
}

/// MachineGate is what stands in front of a machine on the network, which every request passes (Gate).
public enum MachineGate: String, Codable, Sendable, CaseIterable {
    /// open is nothing: the requests go as they are.
    case open
}

/// ManualOrder is the order the user gave to the sessions, the projects and the tasks by dragging them.
public struct ManualOrder: Codable, Sendable, Equatable {
    /// maximumSessions is how many sessions the order keeps, from the top, so it stays small in iCloud;
    /// the sessions past it fall back to their natural place.
    public static let maximumSessions = 1000
    /// maximumRelaunches is how many relaunch times the order keeps, the latest, beside the
    /// sessions within the size of a section; an older relaunched session falls back to its creation.
    public static let maximumRelaunches = 200
    /// maximumTasks is how many tasks the order keeps, from the top; those past it fall back to the
    /// order of the service.
    public static let maximumTasks = 1000

    public var sessions: [String] = []
    public var projects: [String] = []
    /// relaunches holds when the app relaunched each session imported from the history, by session
    /// id: a relaunched session comes on top as a new one would, at that fixed time, whatever its
    /// creation or its later changes.
    public var relaunches: [String: Date] = [:]
    /// tasks are the tasks the user reordered, whatever their space and their parent, those of the
    /// parent last reordered first: only the order of the tasks of one parent among themselves counts.
    public var tasks: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case sessions, projects, relaunches, tasks
    }

    /// init(from:) reads a missing list as empty.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try container.decodeIfPresent([String].self, forKey: .sessions) ?? []
        projects = try container.decodeIfPresent([String].self, forKey: .projects) ?? []
        relaunches = try container.decodeIfPresent([String: Date].self, forKey: .relaunches) ?? [:]
        tasks = try container.decodeIfPresent([String].self, forKey: .tasks) ?? []
    }

    /// pruned returns the order with at most maximumSessions sessions, maximumTasks tasks and
    /// maximumRelaunches relaunches, the latest kept.
    public func pruned() -> ManualOrder {
        var order = self
        if order.sessions.count > Self.maximumSessions {
            order.sessions = Array(order.sessions.prefix(Self.maximumSessions))
        }
        if order.tasks.count > Self.maximumTasks { order.tasks = Array(order.tasks.prefix(Self.maximumTasks)) }
        if order.relaunches.count > Self.maximumRelaunches {
            let kept = order.relaunches.sorted { $0.value > $1.value }.prefix(Self.maximumRelaunches)
            order.relaunches = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        return order
    }
}

/// Integrations are the outside services the user connected. Their tokens live in the SecretStore.
public struct Integrations: Codable, Sendable, Equatable {
    /// gitHubLogin is the login of the connected GitHub account, nil when none is connected.
    public var gitHubLogin: String?

    public init() {}
}
