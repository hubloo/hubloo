import Foundation

/// The calls of the SearchService of a machine.
extension ServiceClient {
    /// search returns the hits of query on the machine, the best first: limit of them (0 for the
    /// default of the service). The archived and imported sessions are always among them: the search
    /// is the one place they appear.
    public func search(_ query: String, limit: Int32 = 0) async throws -> [Hubloo_V1_SearchHit] {
        var parameters = ["query=" + Self.escapeQueryValue(query)]
        if limit > 0 { parameters.append("limit=\(limit)") }
        let response: Hubloo_V1_SearchResponse = try await call(
            "GET", "/v1/search?" + parameters.joined(separator: "&"))
        return response.hits
    }

    /// escapeQueryValue escapes value for the query of a URL, where "&", "=", "+" and "#" mean
    /// something.
    static func escapeQueryValue(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? value
    }
}

extension CharacterSet {
    /// The characters a value of a query keeps as they are.
    fileprivate static let urlQueryValueAllowed = CharacterSet.urlQueryAllowed.subtracting(
        CharacterSet(charactersIn: "&=+#?"))
}

/// SearchResult is a hit of a search, with the machine that found it.
public struct SearchResult: Sendable, Equatable {
    /// machineID is the machine whose service found the hit.
    public let machineID: String
    /// hit is what the service found.
    public let hit: Hubloo_V1_SearchHit

    public init(machineID: String, hit: Hubloo_V1_SearchHit) {
        self.machineID = machineID
        self.hit = hit
    }
}

/// The search across the machines. It reads the services and changes nothing the store shows: it
/// only remembers which machine found each session, for an archived one opened from a hit.
extension Store {
    /// search asks every machine for the hits of query at once and yields the hits found so far each
    /// time one answers, merged the best score first, keeping limit of them (0 for the default of the
    /// services): a machine out of reach, whose request waits for its timeout, holds back none of the
    /// others. It yields no hit at once when the store follows no machine. A machine that fails is
    /// left out; the search throws only when every machine fails. Ending the iteration cancels the
    /// requests still under way.
    public func search(_ query: String, limit: Int32 = 0) -> AsyncThrowingStream<[SearchResult], any Error> {
        // Each update holds those before it: a reader behind takes the latest alone.
        let (stream, continuation) = AsyncThrowingStream.makeStream(
            of: [SearchResult].self, throwing: (any Error).self, bufferingPolicy: .bufferingNewest(1))
        let clients = machines.mapValues(\.client)
        guard !clients.isEmpty else {
            continuation.yield([])
            continuation.finish()
            return stream
        }
        let search = Task {
            var results: [SearchResult] = []
            var failure: (any Error)?
            var answered = 0
            await withTaskGroup(of: MachineSearch.self) { group in
                for (machineID, client) in clients {
                    group.addTask {
                        do {
                            return MachineSearch(
                                machineID: machineID, result: .success(try await client.search(query, limit: limit)))
                        } catch {
                            return MachineSearch(machineID: machineID, result: .failure(error))
                        }
                    }
                }
                for await search in group {
                    switch search.result {
                    case .success(let hits):
                        answered += 1
                        results += hits.map { SearchResult(machineID: search.machineID, hit: $0) }
                        results.sort { lhs, rhs in
                            lhs.hit.score != rhs.hit.score
                                ? lhs.hit.score > rhs.hit.score : lhs.machineID < rhs.machineID
                        }
                        if limit > 0, results.count > Int(limit) { results.removeLast(results.count - Int(limit)) }
                        self.rememberMachines(of: results)
                        continuation.yield(results)
                    case .failure(let error):
                        failure = error
                    }
                }
            }
            if answered == 0, let failure {
                continuation.finish(throwing: failure)
            } else {
                continuation.finish()
            }
        }
        continuation.onTermination = { _ in search.cancel() }
        return stream
    }
}

/// MachineSearch is the answer of one machine to a search. With a tuple of a String and a Result as
/// its element type, the task group of Store.search loses its elements once optimized (a compiler
/// bug of Swift 6.3), so it yields this struct.
private struct MachineSearch: Sendable {
    let machineID: String
    let result: Result<[Hubloo_V1_SearchHit], any Error>
}
