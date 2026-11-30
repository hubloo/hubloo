import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// The inspector of a session: "Session" and its machine at the height of the traffic lights, the
/// context line, then the blocks that have something to show: limits, running agents, tasks, git,
/// CI, commits, then the views of the modules the service sends. An empty block is not built.
public struct InspectorScreen<ModuleContent: View>: View {
    let sessionID: String
    let store: Store
    let source: any InspectorSource
    let modules: ([Hubloo_V1_ModuleState]) -> ModuleContent
    @State private var reading = InspectorReading()
    @Environment(\.theme) private var theme

    /// The inspector of the session sessionID; modules draws the views of the modules of the session,
    /// given all at once in their order, below the built-in blocks.
    public init(
        sessionID: String, store: Store, source: any InspectorSource = EmptyInspectorSource(),
        @ViewBuilder modules: @escaping ([Hubloo_V1_ModuleState]) -> ModuleContent
    ) {
        self.sessionID = sessionID
        self.store = store
        self.source = source
        self.modules = modules
    }

    public var body: some View {
        ScrollView {
            if let state = state {
                VStack(spacing: Spacing.s) {
                    InspectorBlocks(state: state)
                    modules(store.modules(for: sessionID))
                }
                .padding(Spacing.m)
            }
        }
        .background(theme.background)
    }

    private var state: InspectorState? {
        guard let session = store.session(sessionID) else { return nil }
        let machineName = store.machine(of: sessionID).flatMap { store.machineInfo[$0]?.name }
        var state = reading.state(session: session, items: store.items(for: sessionID) ?? [], machineName: machineName)
        state.extra = source.extra(for: sessionID)
        return state
    }
}

/// InspectorReading keeps the state read from the items of a session, and reads it again only when
/// the session, its items or its machine change: a redraw of the inspector never walks the items.
@MainActor
final class InspectorReading {
    private struct Key: Equatable {
        let session: Hubloo_V1_Session
        let items: [Hubloo_V1_Item]
        let machineName: String?
    }

    private var cached: (key: Key, state: InspectorState)?

    func state(session: Hubloo_V1_Session, items: [Hubloo_V1_Item], machineName: String?) -> InspectorState {
        let key = Key(session: session, items: items, machineName: machineName)
        if let cached, cached.key == key { return cached.state }
        let state = InspectorReader.state(session: session, items: items, machineName: machineName)
        cached = (key, state)
        return state
    }
}

extension InspectorScreen where ModuleContent == EmptyView {
    /// The inspector of the session sessionID, without the views of its modules.
    public init(sessionID: String, store: Store, source: any InspectorSource = EmptyInspectorSource()) {
        self.init(sessionID: sessionID, store: store, source: source) { _ in EmptyView() }
    }
}

/// The built-in blocks, from the state of the inspector.
struct InspectorBlocks: View {
    let state: InspectorState

    var body: some View {
        VStack(spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text("Session").textStyle(.heading).accessibilityAddTraits(.isHeader)
                Spacer(minLength: Spacing.s)
                if let machine = state.machineName {
                    Text(machine).textStyle(.subtitle).lineLimit(1)
                }
            }
            .padding(.horizontal, Spacing.xxs)
            if let fraction = state.contextFraction {
                if let runTime = state.runTime, runTime.end == nil {
                    // The duration shows whole minutes: it redraws once a minute, on the minutes of
                    // the session.
                    TimelineView(.periodic(from: runTime.start, by: 60)) { context in
                        ContextStrip(fraction: fraction, duration: runTime.duration(at: context.date))
                    }
                } else {
                    ContextStrip(fraction: fraction, duration: state.runTime?.duration(at: .now))
                }
            }
            LimitsSection(state.extra.limits, reset: state.extra.limitsReset)
            if !state.runningAgents.isEmpty {
                InspectorSection("Agents") {
                    // Only the durations of the running agents tick, every second.
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(state.runningAgents) { agent in
                                Row(agent.name, value: Format.duration(context.date.timeIntervalSince(agent.since))) {
                                    StatusIcon(.working, size: .medium)
                                }
                            }
                        }
                    }
                }
            }
            if !state.tasks.isEmpty {
                InspectorSection("Tâches") {
                    ForEach(state.tasks) { task in
                        Row(task.title) { StatusIcon(task.state, size: .medium) }
                    }
                }
            }
            if let git = state.extra.git { GitBlock(git: git) }
            if let checks = state.extra.checks, !checks.runs.isEmpty { ChecksBlock(checks: checks) }
            if !state.extra.commits.isEmpty {
                InspectorSection("Commits") {
                    CollapsibleList(state.extra.commits, limit: 3) { commit in
                        Row(commit.title, symbol: .commit, value: Format.age(of: commit.date))
                    }
                }
            }
        }
    }
}

/// The git block: the branch and its commits ahead, the folder and its changes, the pull request.
/// Each line is left out when it has nothing to say.
struct GitBlock: View {
    let git: GitSummary

    var body: some View {
        InspectorSection("Git") {
            if let branch = git.branch {
                Row(branch, mono: true) {
                    RowIcon(.branch)
                } trailing: {
                    if git.ahead > 0 {
                        Text("↑\(git.ahead)").accessibilityLabel(GitBlock.aheadLabel(git.ahead))
                    }
                }
            }
            if let folder = git.worktree ?? git.project {
                Row(folder, mono: true) {
                    RowIcon(git.worktree == nil ? .folder : .worktree)
                } trailing: {
                    if git.added > 0 || git.removed > 0 { DiffStats(added: git.added, removed: git.removed) }
                }
            }
            if let pullRequest = git.pullRequest {
                Row(pullRequest.title, value: "#\(pullRequest.number)") {
                    PullRequestIcon(pullRequest.state, size: .medium)
                }
            }
        } accessory: {
            if let url = git.url { ExternalLinkButton(url: url) }
        }
    }

    /// aheadLabel says the commits the branch has that its remote lacks, which the row shows as an
    /// arrow.
    static func aheadLabel(_ ahead: Int) -> String {
        "\(Format.count(ahead)) \(ahead > 1 ? "commits" : "commit") à pousser"
    }
}

/// The CI block, titled with its provider: failures, then runs, then the successes in one line,
/// five lines at most before "N de plus".
struct ChecksBlock: View {
    let checks: CheckSummary

    var body: some View {
        InspectorSection(checks.provider) {
            CollapsibleList(CheckLines.lines(checks.runs), limit: 5) { line in
                switch line {
                case .run(let run):
                    Row(run.name, value: run.duration.map(Format.duration)) {
                        StatusIcon(run.status.icon, size: .medium)
                    }
                case .succeeded(let count):
                    Row("\(Format.count(count)) vérifications réussies") { StatusIcon(.done, size: .medium) }
                }
            }
        } accessory: {
            if let url = checks.url { ExternalLinkButton(url: url) }
        }
    }
}

extension CheckRun.Status {
    var icon: ActivityStatus {
        switch self {
        case .failed: .failed
        case .running: .working
        case .succeeded: .done
        }
    }
}

#Preview("Light") {
    InspectorPreview().previewEnvironment(.light)
}

#Preview("Dark") {
    InspectorPreview().previewEnvironment(.dark)
}

private struct InspectorPreview: View {
    @Environment(\.theme) private var theme

    var body: some View {
        var state = InspectorState()
        state.machineName = "MacBook Pro"
        state.contextFraction = 0.42
        state.runTime = SessionRunTime(start: .now.addingTimeInterval(-725), end: nil)
        state.runningAgents = [RunningAgent(id: "1", name: "Sécurité", since: .now.addingTimeInterval(-72))]
        state.tasks = [
            AgentTask(id: "1", title: "Lire l'auth actuelle", state: .taskDone),
            AgentTask(id: "2", title: "Lancer les tests", state: .taskActive),
            AgentTask(id: "3", title: "Nettoyer les routes", state: .taskPending),
        ]
        state.extra = InspectorPreviewData.extra
        return ScrollView { InspectorBlocks(state: state) }
            .frame(width: Size.inspector, height: Size.readableChat)
            .background(theme.background)
    }
}

/// What the previews of the inspector add beyond the items.
enum InspectorPreviewData {
    static var extra: InspectorExtra {
        var extra = InspectorExtra()
        extra.limits = [UsageLimit(name: "Semaine", fraction: 0.38), UsageLimit(name: "Fable", fraction: 0.71)]
        extra.limitsReset = "reset lun. 9 h"
        var git = GitSummary()
        git.branch = "feat/auth-middleware"
        git.ahead = 3
        git.worktree = "auth"
        git.added = 48
        git.removed = 24
        git.pullRequest = PullRequestSummary(title: "Auth en middleware", number: 142, state: .open)
        extra.git = git
        extra.checks = CheckSummary(
            provider: "GitHub Actions",
            runs: [
                CheckRun(id: "e2e", name: "e2e", status: .failed, duration: 120),
                CheckRun(id: "build", name: "build", status: .running, duration: 60),
            ] + (1...6).map { CheckRun(id: "ok\($0)", name: "check \($0)", status: .succeeded) })
        extra.commits = (1...12).map {
            CommitSummary(id: "c\($0)", title: "Commit \($0)", date: .now.addingTimeInterval(Double(-$0) * 120))
        }
        return extra
    }
}
