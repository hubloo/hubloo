import DesignSystem
import Foundation
import Kit
import Testing

@testable import Inspector

@Suite struct InspectorReaderTests {
    private func call(_ name: String, _ input: String, status: Hubloo_V1_ToolCallStatus = .succeeded, position: Int64)
        -> Hubloo_V1_Item
    {
        var item = Hubloo_V1_Item()
        item.id = "itm_\(position)"
        item.position = position
        item.createTime.seconds = 1_000
        var call = Hubloo_V1_ToolCall()
        call.toolUseID = "tu_\(position)"
        call.name = name
        call.inputJson = input
        call.status = status
        item.content = .toolCall(call)
        return item
    }

    private func turn(
        input: Int64, cacheRead: Int64, context: Int64 = 0, window: Int64 = 0, position: Int64
    ) -> Hubloo_V1_Item {
        var item = Hubloo_V1_Item()
        item.position = position
        var turn = Hubloo_V1_TurnEnded()
        turn.inputTokens = input
        turn.cacheReadTokens = cacheRead
        turn.contextTokens = context
        turn.contextWindow = window
        item.content = .turnEnded(turn)
        return item
    }

    @Test func theContextIsWhatTheLastRequestOfTheLastTurnRead() {
        let items = [
            turn(input: 1, cacheRead: 1, position: 1),
            turn(input: 30, cacheRead: 900_000, context: 250_000, window: 1_000_000, position: 2),
        ]
        #expect(InspectorReader.contextFraction(items, model: "") == 0.25)
    }

    @Test func theContextFallsBackOnTheSumAndTheNameOfTheModel() {
        let items = [turn(input: 1, cacheRead: 1, position: 1), turn(input: 20_000, cacheRead: 64_000, position: 2)]
        #expect(InspectorReader.contextFraction(items, model: "") == 0.42)
        #expect(InspectorReader.contextFraction(items, model: "claude-opus-5-5[1m]") == 0.084)
        #expect(InspectorReader.contextFraction([], model: "") == nil)
        #expect(InspectorReader.contextWindow(of: "claude-opus-5-5[1m]") == 1_000_000)
    }

    @Test func theContextIsFullAtMost() {
        let items = [turn(input: 0, cacheRead: 0, context: 300_000, window: 200_000, position: 1)]
        #expect(InspectorReader.contextFraction(items, model: "") == 1)
    }

    @Test func tasksFollowTheLastTodoList() {
        let items = [
            call("TodoWrite", #"{"todos":[{"content":"vieux","status":"pending"}]}"#, position: 1),
            call(
                "TodoWrite",
                #"{"todos":[{"content":"Lire","status":"completed"},{"content":"Tester","status":"in_progress"},{"content":"Nettoyer","status":"pending"}]}"#,
                position: 2),
        ]
        let tasks = InspectorReader.tasks(items)
        #expect(tasks.map(\.title) == ["Lire", "Tester", "Nettoyer"])
        #expect(tasks.map(\.state) == [.taskDone, .taskActive, .taskPending])
    }

    @Test func tasksFollowTheirCreationsAndUpdates() {
        let items = [
            call("TaskCreate", #"{"subject":"Lire"}"#, position: 1),
            call("TaskCreate", #"{"subject":"Tester"}"#, position: 2),
            call("TaskUpdate", #"{"taskId":"1","status":"completed"}"#, position: 3),
            call("TaskUpdate", #"{"taskId":"2","status":"deleted"}"#, position: 4),
        ]
        #expect(InspectorReader.tasks(items) == [AgentTask(id: "1", title: "Lire", state: .taskDone)])
    }

    @Test func onlyRunningSubAgentsAreListed() {
        let items = [
            call("Agent", #"{"subagent_type":"Sécurité"}"#, status: .running, position: 1),
            call("Agent", #"{"subagent_type":"Doc"}"#, position: 2),
        ]
        #expect(InspectorReader.runningAgents(items).map(\.name) == ["Sécurité"])
    }

    @Test func theStateNamesTheMachineAndTimesTheSession() {
        var session = Hubloo_V1_Session()
        session.state = .working
        session.createTime.seconds = 1_000
        let state = InspectorReader.state(session: session, items: [], machineName: "MacBook Pro")
        #expect(state.machineName == "MacBook Pro")
        #expect(state.runTime?.duration(at: Date(timeIntervalSince1970: 1_725)) == 725)
        #expect(InspectorReader.state(session: session, items: [], machineName: "").machineName == nil)
    }

    @Test func aRestingSessionStopsItsTimeAtItsLastChange() {
        var session = Hubloo_V1_Session()
        session.state = .done
        session.createTime.seconds = 1_000
        session.updateTime.seconds = 1_300
        let runTime = InspectorReader.state(session: session, items: [], machineName: nil).runTime
        #expect(runTime?.duration(at: Date(timeIntervalSince1970: 9_000)) == 300)
    }

    @Test func checksPutFailuresFirstAndGroupSuccesses() {
        let runs = [
            CheckRun(id: "a", name: "a", status: .succeeded), CheckRun(id: "b", name: "b", status: .running),
            CheckRun(id: "c", name: "c", status: .failed), CheckRun(id: "d", name: "d", status: .succeeded),
        ]
        #expect(CheckLines.lines(runs).map(\.id) == ["c", "b", "succeeded"])
        #expect(CheckLines.lines([runs[0]]).map(\.id) == ["a"])
    }
}
