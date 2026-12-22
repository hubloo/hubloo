import Foundation

/// The commands on the execution of a task: its sub-tasks to do, done by one chat or by agents in
/// parallel. Each answers the task as it then stands, which shows at once.
extension TaskBoard {
    /// startExecution has the sub-tasks to do of a task done, by who mode says, the sessions taking
    /// the settings of the user prepared for the machine of the tasks (Store.prepare). Settings
    /// prepared for another machine throw StoreError.preparedForAnotherMachine, and nothing goes.
    public func startExecution(
        of taskID: String, mode: Hubloo_V1_TaskExecutionMode, settings: PreparedSnapshot
    ) async throws {
        guard settings.machineID == machineID else {
            throw StoreError.preparedForAnotherMachine(machineID ?? "")
        }
        hold(
            try await command { client, id in
                try await client.startExecution(
                    .with {
                        $0.taskID = taskID
                        $0.mode = mode
                        $0.settings = settings.message
                        $0.commandID = id
                    })
            })
    }

    /// pauseExecution starts no new sub-task of a task; those that run go to their end.
    public func pauseExecution(of taskID: String) async throws {
        hold(try await command { client, _ in try await client.pauseExecution(of: taskID) })
    }

    /// resumeExecution goes on with the paused execution of a task.
    public func resumeExecution(of taskID: String) async throws {
        hold(try await command { client, _ in try await client.resumeExecution(of: taskID) })
    }
}

/// The calls of the TaskService on the intention and the execution of a task.
extension ServiceClient {
    /// intention returns the document of the intention of a task, in Markdown, empty without one.
    func intention(of taskID: String) async throws -> String {
        let response: Hubloo_V1_GetIntentionResponse = try await get("/v1/tasks/\(taskID)/intention")
        return response.document
    }

    /// startExecution starts the execution request describes, once per its command_id.
    func startExecution(_ request: Hubloo_V1_StartExecutionRequest) async throws -> Hubloo_V1_Task {
        let response: Hubloo_V1_StartExecutionResponse = try await call(
            "POST", "/v1/tasks/\(request.taskID)/execution", body: request)
        return response.task
    }

    /// pauseExecution pauses the execution of a task.
    func pauseExecution(of taskID: String) async throws -> Hubloo_V1_Task {
        let response: Hubloo_V1_PauseExecutionResponse = try await call(
            "POST", "/v1/tasks/\(taskID)/execution/pause", body: Hubloo_V1_PauseExecutionRequest())
        return response.task
    }

    /// resumeExecution resumes the execution of a task.
    func resumeExecution(of taskID: String) async throws -> Hubloo_V1_Task {
        let response: Hubloo_V1_ResumeExecutionResponse = try await call(
            "POST", "/v1/tasks/\(taskID)/execution/resume", body: Hubloo_V1_ResumeExecutionRequest())
        return response.task
    }
}
