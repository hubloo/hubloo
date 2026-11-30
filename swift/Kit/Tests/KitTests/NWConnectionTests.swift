import Foundation
import Network
import Testing

@testable import Kit

@Suite(.timeLimit(.minutes(1))) struct NWConnectionTests {
    @Test func readyThrowsInATaskAlreadyCancelled() async {
        let connection = NWConnection(to: .unix(path: "/nonexistent/hubloo.sock"), using: .tcp)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await connection.ready()
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        connection.cancel()
    }

    @Test func aResultBeforeTheContinuationIsKept() async throws {
        let once = OnceContinuation<Int>()
        once.resume(with: .success(1))
        once.resume(with: .success(2))

        let value = try await withCheckedThrowingContinuation { once.attach($0) }

        #expect(value == 1)
    }

    @Test func onlyTheFirstResultResumes() async throws {
        let once = OnceContinuation<Int>()
        let waiting = Task { try await withCheckedThrowingContinuation { once.attach($0) } }

        once.resume(with: .failure(CancellationError()))
        once.resume(with: .success(2))

        await #expect(throws: CancellationError.self) { try await waiting.value }
    }
}
