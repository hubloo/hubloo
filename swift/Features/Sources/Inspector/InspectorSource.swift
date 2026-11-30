import DesignSystem
import Foundation

/// InspectorExtra is what the inspector shows beyond the items of the session: the limits of the
/// subscription, git, the CI and the commits. Every part is empty until a source fills it, and an
/// empty part shows nothing.
public struct InspectorExtra: Equatable, Sendable {
    public var limits: [UsageLimit] = []
    /// The reset of the limits, already written: "reset lun. 9 h".
    public var limitsReset: String?
    public var git: GitSummary?
    public var checks: CheckSummary?
    /// The latest commits, the newest first.
    public var commits: [CommitSummary] = []

    public init() {}
}

/// GitSummary is the git block: the branch, the folder the session works in, its pull request.
public struct GitSummary: Equatable, Sendable {
    public var branch: String?
    /// The commits ahead of the remote.
    public var ahead = 0
    /// The worktree the session works in, nil for the folder of the project.
    public var worktree: String?
    /// The project, named when there is no worktree.
    public var project: String?
    public var added = 0
    public var removed = 0
    public var pullRequest: PullRequestSummary?
    public var url: URL?

    public init() {}
}

/// PullRequestSummary is the pull request of a branch.
public struct PullRequestSummary: Equatable, Sendable {
    public let title: String
    public let number: Int
    public let state: PullRequestState

    public init(title: String, number: Int, state: PullRequestState) {
        self.title = title
        self.number = number
        self.state = state
    }
}

/// CheckSummary is the CI block: its provider and its runs.
public struct CheckSummary: Equatable, Sendable {
    /// The name of the provider, the title of the block: "GitHub Actions".
    public let provider: String
    public let runs: [CheckRun]
    public let url: URL?

    public init(provider: String, runs: [CheckRun], url: URL? = nil) {
        self.provider = provider
        self.runs = runs
        self.url = url
    }
}

/// CheckRun is a run of the CI.
public struct CheckRun: Identifiable, Equatable, Sendable {
    public enum Status: Sendable, Equatable {
        case failed
        case running
        case succeeded
    }

    public let id: String
    public let name: String
    public let status: Status
    public let duration: TimeInterval?

    public init(id: String, name: String, status: Status, duration: TimeInterval? = nil) {
        self.id = id
        self.name = name
        self.status = status
        self.duration = duration
    }
}

/// CommitSummary is a commit of the branch.
public struct CommitSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let date: Date

    public init(id: String, title: String, date: Date) {
        self.id = id
        self.title = title
        self.date = date
    }
}

/// InspectorSource fills what the inspector cannot read from the items of a session. The modules
/// of the service will send it as views; until then EmptyInspectorSource fills nothing.
@MainActor
public protocol InspectorSource {
    func extra(for sessionID: String) -> InspectorExtra
}

/// EmptyInspectorSource fills nothing: the limits, git, CI and commits blocks stay hidden.
public struct EmptyInspectorSource: InspectorSource {
    public init() {}

    public func extra(for sessionID: String) -> InspectorExtra {
        InspectorExtra()
    }
}

/// CheckLines orders the runs of the CI block: the failures, then those running, then the
/// successes grouped in one line.
public enum CheckLines {
    /// A line of the block.
    public enum Line: Identifiable, Equatable, Sendable {
        case run(CheckRun)
        case succeeded(count: Int)

        public var id: String {
            switch self {
            case .run(let run): run.id
            case .succeeded: "succeeded"
            }
        }
    }

    public static func lines(_ runs: [CheckRun]) -> [Line] {
        let failed = runs.filter { $0.status == .failed }.map(Line.run)
        let running = runs.filter { $0.status == .running }.map(Line.run)
        let succeeded = runs.filter { $0.status == .succeeded }
        let grouped: [Line] =
            switch succeeded.count {
            case 0: []
            case 1: [.run(succeeded[0])]
            default: [.succeeded(count: succeeded.count)]
            }
        return failed + running + grouped
    }
}
