import Foundation
import Kit
import SwiftProtobuf

/// SyntheticSidebar is the sessions of a heavy user made up for the performance tests of the lists:
/// sessions spread over a few machines and many projects, most in a git repository with a branch,
/// some with a pull request and uncommitted lines, some in a folder outside any repository, then
/// thousands of archived sessions imported from
/// the history, which no list shows but the store holds. The same seed always gives the same
/// sessions, so two measurements compare.
///
/// Only the sessions asked work: their spinners turn by Core Animation, outside the main thread.
public struct SyntheticSidebar: Sendable {
    /// The machines the sessions run on.
    public static let machines = ["mac_perf_a", "mac_perf_b", "mac_perf_c"]
    /// The names the projects are made from, each followed by a number.
    static let projectNames = [
        "service-api", "landing", "scraper", "docs", "billing", "mobile-app", "design-system", "infra", "search",
        "notifications",
    ]
    private static let titleWords = [
        "Auth", "en", "middleware", "Pagination", "des", "users", "Retry", "avec", "backoff", "Relecture", "du",
        "guide", "Cache", "Migration", "SQL", "Tests", "flaky", "Refonte", "écran", "réglages", "Index", "recherche",
    ]

    /// The sessions, every machine mixed, in no order.
    public let sessions: [Hubloo_V1_Session]
    /// The git states of the sessions in a repository, by session id.
    public let gitStates: [String: Hubloo_V1_GitState]
    /// The projects of each machine.
    public let projects: [String: [Hubloo_V1_Project]]
    /// The folders of the user: the folder of each project on its machine.
    public let folders: FolderList
    /// When the sessions were last changed from: the latest changed then.
    public let now: Date

    /// The sessions of the user the lists are measured for, archived imports included.
    public static let heavyUserTotal = 8_849

    /// sessionCount sessions made from seed, about ten per project, the workingCount latest of them
    /// working, and archivedCount archived sessions imported from the history, older than all of them.
    public init(
        sessionCount: Int, workingCount: Int = 0, archivedCount: Int = 0, seed: UInt64 = 11,
        now: Date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    ) {
        var random = SeededRandom(seed: seed)
        let projectCount = max(1, sessionCount / 10)
        let projects = Self.makeProjects(count: projectCount)
        var sessions: [Hubloo_V1_Session] = []
        var gitStates: [String: Hubloo_V1_GitState] = [:]
        for index in 0..<sessionCount {
            let projectIndex = random.next(in: 0...(projectCount - 1))
            let machine = Self.machines[projectIndex % Self.machines.count]
            let project = projects[machine]?.first { $0.id == "prj_\(projectIndex)" }
            let minutesAgo = Double(index) * 7 + Double(random.next(in: 0...6))
            var session = Self.makeSession(
                id: "ses_\(index)", machine: machine, folder: project?.folder,
                changed: now.addingTimeInterval(-minutesAgo * 60), random: &random)
            if index < workingCount { session.state = .working }
            // One session in ten works in a folder outside any repository, which its row names.
            guard let project, random.next(in: 0...9) > 0 else {
                session.cwd = "/Users/perf/Desktop/scratch-\(index)"
                gitStates[session.id] = .with {
                    $0.sessionID = session.id
                    $0.cwd = session.cwd
                    $0.isRepo = false
                }
                sessions.append(session)
                continue
            }
            sessions.append(session)
            gitStates[session.id] = Self.makeGitState(
                of: session, in: project, number: index + 1, random: &random)
        }
        let archivedStart = Double(sessionCount) * 7 + 60
        for index in 0..<archivedCount {
            let machine = Self.machines[index % Self.machines.count]
            let folder = projects[machine]?.randomElement(using: &random)?.folder
            let changed = now.addingTimeInterval(-(archivedStart + Double(index) * 30) * 60)
            var session = Self.makeSession(
                id: "ses_imported_\(index)", machine: machine, folder: folder, changed: changed, random: &random)
            session.state = .done
            session.unread = false
            session.imported = true
            session.archived = true
            sessions.append(session)
        }
        self.sessions = sessions
        self.gitStates = gitStates
        self.projects = projects
        folders = Self.makeFolders(of: projects, created: now)
        self.now = now
    }

    /// makeFolders makes the folders of the user: the folder of each project on its machine.
    private static func makeFolders(of projects: [String: [Hubloo_V1_Project]], created: Date) -> FolderList {
        FolderList(
            folders: machines.flatMap { machine in
                (projects[machine] ?? []).map { project in
                    Folder(
                        id: project.id, name: project.name, remote: project.remote,
                        paths: [machine: project.folder], created: created)
                }
            })
    }

    /// makeProjects makes count projects, spread over the machines.
    private static func makeProjects(count: Int) -> [String: [Hubloo_V1_Project]] {
        var projects: [String: [Hubloo_V1_Project]] = [:]
        for index in 0..<count {
            let machine = machines[index % machines.count]
            let name = "\(projectNames[index % projectNames.count])-\(index)"
            projects[machine, default: []].append(
                .with {
                    $0.id = "prj_\(index)"
                    $0.name = name
                    $0.folder = "/Users/perf/code/\(name)"
                    // A third of the projects are local, without a remote.
                    $0.remote = index % 3 == 0 ? "" : "github.com/hubloo/\(name)"
                })
        }
        return projects
    }

    /// makeSession makes a session in folder, last changed at changed, in any state but working.
    private static func makeSession(
        id: String, machine: String, folder: String?, changed: Date, random: inout SeededRandom
    ) -> Hubloo_V1_Session {
        let title = (0..<random.next(in: 3...7)).map { _ in titleWords[random.next(in: 0...(titleWords.count - 1))] }
        let states: [Hubloo_V1_SessionState] = [.waiting, .waiting, .done, .done, .interrupted, .failed]
        let state = states[random.next(in: 0...(states.count - 1))]
        let unread = random.next(in: 0...4) == 0
        return .with {
            $0.id = id
            $0.machineID = machine
            $0.title = title.joined(separator: " ")
            $0.cwd = folder ?? "/Users/perf/scratch"
            $0.state = state
            $0.unread = unread
            $0.updateTime = Google_Protobuf_Timestamp(date: changed)
            $0.createTime = Google_Protobuf_Timestamp(date: changed.addingTimeInterval(-90 * 60))
        }
    }

    /// makeGitState makes the git state of session in project: half in a worktree on a branch of its
    /// own, a third of those with a pull request, some with lines not committed.
    private static func makeGitState(
        of session: Hubloo_V1_Session, in project: Hubloo_V1_Project, number: Int, random: inout SeededRandom
    ) -> Hubloo_V1_GitState {
        let words = session.title.split(separator: " ")
        let inWorktree = random.next(in: 0...1) == 0
        let added = Int32(random.next(in: 0...3) == 0 ? random.next(in: 1...400) : 0)
        let removed = Int32(random.next(in: 0...3) == 0 ? random.next(in: 1...200) : 0)
        let pullRequest: Hubloo_V1_PullRequestState? =
            inWorktree && random.next(in: 0...2) == 0 ? [.open, .draft, .merged, .closed][random.next(in: 0...3)] : nil
        return .with {
            $0.sessionID = session.id
            $0.cwd = session.cwd
            $0.projectID = project.id
            $0.isRepo = true
            $0.root = project.folder
            $0.branch = inWorktree ? "feat/\(words.prefix(3).joined(separator: "-").lowercased())" : "main"
            $0.worktree = inWorktree ? "\(project.folder)-\(session.id)" : ""
            $0.added = added
            $0.removed = removed
            if let pullRequest {
                $0.pullRequest = .with {
                    $0.number = Int32(number)
                    $0.state = pullRequest
                }
            }
        }
    }

    /// The sessions of the machine machine.
    public func sessions(of machine: String) -> [Hubloo_V1_Session] {
        sessions.filter { $0.machineID == machine }
    }

    /// The snapshot of a store holding every machine.
    public var snapshot: StoreSnapshot {
        StoreSnapshot(
            machines: Dictionary(
                uniqueKeysWithValues: Self.machines.map { machine in
                    let sessions = sessions(of: machine)
                    let ids = Set(sessions.map(\.id))
                    let git = gitStates.filter { ids.contains($0.key) }
                    return (
                        machine,
                        StoreSnapshot.MachineSnapshot(
                            sessions: sessions, gitStates: git, projects: projects[machine] ?? [])
                    )
                }))
    }

    /// The hits a machine finds for any query: half its sessions by title, then as many passages of
    /// their conversations.
    public func searchHits(of machine: String) -> [Hubloo_V1_SearchHit] {
        let found = sessions(of: machine).filter { !$0.archived }.enumerated().filter { $0.offset % 2 == 0 }.map(
            \.element)
        let titles = found.map { session in
            Hubloo_V1_SearchHit.with {
                $0.session = .with {
                    $0.sessionID = session.id
                    $0.title = session.title
                }
                $0.time = session.updateTime
            }
        }
        let passages = found.map { session in
            Hubloo_V1_SearchHit.with {
                $0.item = .with {
                    $0.sessionID = session.id
                    $0.sessionTitle = session.title
                    $0.itemID = "itm_\(session.id)"
                    $0.snippet = [
                        .with { $0.text = "… le middleware valide chaque " },
                        .with {
                            $0.text = "requête"
                            $0.match = true
                        },
                        .with { $0.text = " avant la route …" },
                    ]
                }
                $0.time = session.updateTime
            }
        }
        return titles + passages
    }
}
