import Foundation

/// TimeoutError is thrown by an operation that did not end in time.
public struct TimeoutError: Error, Equatable {
    public init() {}
}

/// Runs operation, cancelling it and throwing TimeoutError once timeout has passed; the operation
/// must end when cancelled, as the async calls of NWConnection do.
func withTimeout<Value: Sendable>(
    _ timeout: Duration, operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withThrowingTaskGroup(of: Value?.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: timeout)
            return nil
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() ?? nil else { throw TimeoutError() }
        return value
    }
}
