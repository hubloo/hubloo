import DesignSystem
import Foundation
import Kit

/// InspectorState is what the built-in blocks of the inspector show of a session, read from the
/// Store: the machine, the context, the sub-agents running and the tasks of the agent. The limits,
/// git, the CI and the commits come from an InspectorSource until their modules send them.
public struct InspectorState: Equatable, Sendable {
    /// The name of the machine the session runs on.
    public var machineName: String?
    /// The used fraction of the context of the model, nil before the first turn ends.
    public var contextFraction: Double?
    /// When the session has run, which the inspector turns into a duration as the clock goes.
    public var runTime: SessionRunTime?
    /// The sub-agents running now.
    public var runningAgents: [RunningAgent] = []
    /// The tasks of the agent, nil when it made none.
    public var tasks: [AgentTask] = []
    /// What the source adds: limits, git, CI, commits.
    public var extra = InspectorExtra()

    public init() {}
}

/// SessionRunTime is when a session started and, once it rests, when it last changed.
public struct SessionRunTime: Equatable, Sendable {
    /// start is the creation of the session.
    public let start: Date
    /// end is the last change of a resting session, nil while it works and its time still runs.
    public let end: Date?

    public init(start: Date, end: Date?) {
        self.start = start
        self.end = end
    }

    /// duration is how long the session has run at now.
    public func duration(at now: Date) -> TimeInterval {
        max((end ?? now).timeIntervalSince(start), 0)
    }
}

/// RunningAgent is a sub-agent at work.
public struct RunningAgent: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let since: Date
}

/// AgentTask is a task of the agent, from its TodoWrite or its TaskCreate and TaskUpdate.
public struct AgentTask: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    /// Its state: taskPending, taskActive or taskDone.
    public let state: ActivityStatus
}

/// InspectorReader reads the state of the inspector from the items of a session. It is pure.
public enum InspectorReader {
    /// The context of a model guessed from its name, for a turn that does not say its window: a
    /// million for the models named with [1m], else 200 000.
    public static func contextWindow(of model: String) -> Int64 {
        model.lowercased().contains("[1m]") ? 1_000_000 : 200_000
    }

    /// The state of the given session, items and machine.
    public static func state(
        session: Hubloo_V1_Session, items: [Hubloo_V1_Item], machineName: String?
    ) -> InspectorState {
        var state = InspectorState()
        state.machineName = machineName.flatMap { $0.isEmpty ? nil : $0 }
        state.contextFraction = contextFraction(items, model: session.settings.model)
        if session.hasCreateTime {
            let isBusy = session.state == .working || session.state == .starting
            let end = isBusy || !session.hasUpdateTime ? nil : session.updateTime.date
            state.runTime = SessionRunTime(start: session.createTime.date, end: end)
        }
        state.runningAgents = runningAgents(items)
        state.tasks = tasks(items)
        return state
    }

    /// The context the last turn left filled, over the window of the model. A turn that does not
    /// say what its last request read counts all it read, which overstates a turn of several
    /// requests; one that does not say its window falls back to the name of the model.
    static func contextFraction(_ items: [Hubloo_V1_Item], model: String) -> Double? {
        let last = items.last { item in
            if case .turnEnded = item.content, item.agentID.isEmpty { return true }
            return false
        }
        guard case .turnEnded(let turn) = last?.content else { return nil }
        let used =
            turn.contextTokens > 0
            ? turn.contextTokens : turn.inputTokens + turn.cacheReadTokens + turn.cacheWriteTokens
        let window = turn.contextWindow > 0 ? turn.contextWindow : contextWindow(of: model)
        return min(Double(used) / Double(window), 1)
    }

    static func runningAgents(_ items: [Hubloo_V1_Item]) -> [RunningAgent] {
        items.compactMap { item in
            guard case .toolCall(let call) = item.content, call.name == "Agent" || call.name == "Task",
                call.status == .running
            else { return nil }
            let input = JSONObject(call.inputJson)
            let name = input.string("subagent_type") ?? input.string("description") ?? "Agent"
            return RunningAgent(id: call.toolUseID, name: name, since: item.createTime.date)
        }
    }

    /// The tasks: the list of the last TodoWrite, or those TaskCreate made, as TaskUpdate left them.
    static func tasks(_ items: [Hubloo_V1_Item]) -> [AgentTask] {
        var tasks: [AgentTask] = []
        for item in items where item.agentID.isEmpty {
            guard case .toolCall(let call) = item.content else { continue }
            let input = JSONObject(call.inputJson)
            switch call.name {
            case "TodoWrite":
                tasks = input.objects("todos").enumerated().map { index, todo in
                    AgentTask(
                        id: todo.string("id") ?? String(index + 1), title: todo.string("content") ?? "",
                        state: taskState(todo.string("status")))
                }
            case "TaskCreate":
                let title = input.string("subject") ?? input.string("description") ?? ""
                tasks.append(AgentTask(id: String(tasks.count + 1), title: title, state: .taskPending))
            case "TaskUpdate":
                guard let id = input.string("taskId"), let index = tasks.firstIndex(where: { $0.id == id }) else {
                    continue
                }
                let task = tasks[index]
                if input.string("status") == "deleted" {
                    tasks.remove(at: index)
                } else {
                    tasks[index] = AgentTask(
                        id: id, title: input.string("subject") ?? task.title,
                        state: input.string("status").map(taskState) ?? task.state)
                }
            default:
                continue
            }
        }
        return tasks.filter { !$0.title.isEmpty }
    }

    private static func taskState(_ status: String?) -> ActivityStatus {
        switch status {
        case "completed": .taskDone
        case "in_progress": .taskActive
        default: .taskPending
        }
    }
}

/// JSONObject reads the JSON input of a tool call; a malformed one reads as empty.
struct JSONObject {
    private let values: [String: Any]

    init(_ json: String) {
        values = ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]) ?? [:]
    }

    private init(values: [String: Any]) {
        self.values = values
    }

    func string(_ key: String) -> String? {
        if let text = values[key] as? String { return text }
        if let number = values[key] as? NSNumber { return number.stringValue }
        return nil
    }

    func objects(_ key: String) -> [JSONObject] {
        (values[key] as? [[String: Any]])?.map { JSONObject(values: $0) } ?? []
    }
}
