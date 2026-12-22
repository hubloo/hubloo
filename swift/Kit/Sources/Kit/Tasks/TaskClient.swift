import Foundation

/// The calls of the TaskService of a machine: the spaces, the tasks and what they hold.
extension ServiceClient {
    /// spaces returns the spaces of the user, in their order.
    func spaces() async throws -> [Hubloo_V1_Space] {
        let response: Hubloo_V1_ListSpacesResponse = try await get("/v1/spaces")
        return response.spaces
    }

    /// createSpace creates a space, once per commandID.
    func createSpace(name: String, commandID: String) async throws -> Hubloo_V1_Space {
        let request = Hubloo_V1_CreateSpaceRequest.with {
            $0.name = name
            $0.commandID = commandID
        }
        let response: Hubloo_V1_CreateSpaceResponse = try await call("POST", "/v1/spaces", body: request)
        return response.space
    }

    /// renameSpace renames a space.
    func renameSpace(_ spaceID: String, name: String) async throws -> Hubloo_V1_Space {
        let response: Hubloo_V1_UpdateSpaceResponse = try await call(
            "PATCH", "/v1/spaces/\(spaceID)", body: Hubloo_V1_UpdateSpaceRequest.with { $0.name = name })
        return response.space
    }

    /// placeSpace moves a space right before another, or last.
    func placeSpace(_ spaceID: String, before otherID: String?) async throws {
        let request = Hubloo_V1_PlaceSpaceRequest.with { $0.beforeSpaceID = otherID ?? "" }
        let _: Hubloo_V1_PlaceSpaceResponse = try await call("POST", "/v1/spaces/\(spaceID)/place", body: request)
    }

    /// deleteSpace deletes a space with its tasks.
    func deleteSpace(_ spaceID: String) async throws {
        let _: Hubloo_V1_DeleteSpaceResponse = try await call("DELETE", "/v1/spaces/\(spaceID)")
    }

    /// tasks returns every task of a space, those of one parent in their order.
    func tasks(of spaceID: String) async throws -> [Hubloo_V1_Task] {
        let response: Hubloo_V1_ListTasksResponse = try await get("/v1/spaces/\(spaceID)/tasks")
        return response.tasks
    }

    /// task returns a task with its comments and the artefacts it sees.
    func task(_ taskID: String) async throws -> Hubloo_V1_GetTaskResponse {
        try await get("/v1/tasks/\(taskID)")
    }

    /// createTask creates the task request describes.
    func createTask(_ request: Hubloo_V1_CreateTaskRequest) async throws -> Hubloo_V1_Task {
        let response: Hubloo_V1_CreateTaskResponse = try await call("POST", "/v1/tasks", body: request)
        return response.task
    }

    /// updateTask changes the fields request sets of its task.
    func updateTask(_ request: Hubloo_V1_UpdateTaskRequest) async throws -> Hubloo_V1_Task {
        let response: Hubloo_V1_UpdateTaskResponse = try await call(
            "PATCH", "/v1/tasks/\(request.taskID)", body: request)
        return response.task
    }

    /// placeTask moves a task right before another of its parent, or last.
    func placeTask(_ taskID: String, before otherID: String?) async throws {
        let request = Hubloo_V1_PlaceTaskRequest.with { $0.beforeTaskID = otherID ?? "" }
        let _: Hubloo_V1_PlaceTaskResponse = try await call("POST", "/v1/tasks/\(taskID)/place", body: request)
    }

    /// deleteTask deletes a task with its sub-tasks.
    func deleteTask(_ taskID: String) async throws {
        let _: Hubloo_V1_DeleteTaskResponse = try await call("DELETE", "/v1/tasks/\(taskID)")
    }

    /// addCriterion adds a criterion to a task, once per commandID.
    func addCriterion(_ text: String, to taskID: String, commandID: String) async throws {
        let request = Hubloo_V1_AddCriterionRequest.with {
            $0.text = text
            $0.commandID = commandID
        }
        let _: Hubloo_V1_AddCriterionResponse = try await call(
            "POST", "/v1/tasks/\(taskID)/criteria", body: request)
    }

    /// updateCriterion changes the fields request sets of its criterion.
    func updateCriterion(_ request: Hubloo_V1_UpdateCriterionRequest) async throws {
        let _: Hubloo_V1_UpdateCriterionResponse = try await call(
            "PATCH", "/v1/tasks/\(request.taskID)/criteria/\(request.criterionID)", body: request)
    }

    /// deleteCriterion removes a criterion of a task.
    func deleteCriterion(_ criterionID: String, of taskID: String) async throws {
        let _: Hubloo_V1_DeleteCriterionResponse = try await call(
            "DELETE", "/v1/tasks/\(taskID)/criteria/\(criterionID)")
    }

    /// addComment adds a comment to a task, once per commandID.
    func addComment(_ text: String, to taskID: String, commandID: String) async throws {
        let request = Hubloo_V1_AddCommentRequest.with {
            $0.text = text
            $0.commandID = commandID
        }
        let _: Hubloo_V1_AddCommentResponse = try await call("POST", "/v1/tasks/\(taskID)/comments", body: request)
    }

    /// addLink adds a link to the artefacts a task sees, once per commandID.
    func addLink(_ url: String, to taskID: String, commandID: String) async throws {
        let request = Hubloo_V1_AddLinkRequest.with {
            $0.url = url
            $0.commandID = commandID
        }
        let _: Hubloo_V1_AddLinkResponse = try await call("POST", "/v1/tasks/\(taskID)/artefacts", body: request)
    }

    /// fileTimeout bounds the sending of a file, which takes the time its bytes take.
    static let fileTimeout = Duration.seconds(600)

    /// addFile adds a file named name, whose bytes are content, to the artefacts a task sees, once per
    /// commandID.
    func addFile(_ content: Data, named name: String, to taskID: String, commandID: String) async throws {
        let query = "name=\(Self.escapeQueryValue(name))&command_id=\(Self.escapeQueryValue(commandID))"
        let response = try await transport.send(
            HTTPRequest(
                method: "POST", path: "/v1/tasks/\(taskID)/artefacts/file?\(query)",
                headers: ["Accept": Self.protobuf, "Content-Type": "application/octet-stream"], body: content,
                timeout: Self.fileTimeout))
        guard (200..<300).contains(response.status) else { throw APIError(response) }
    }
}
