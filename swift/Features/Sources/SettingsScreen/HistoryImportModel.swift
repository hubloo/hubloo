import DesignSystem
import FeatureCore
import Foundation
import Kit
import Observation

/// ImportLine is what the progress line of an import shows.
public struct ImportLine: Equatable, Sendable {
    /// status is the state of the import, as an icon.
    public let status: ActivityStatus
    /// done and total are the conversations gone through, and the conversations to go through; 0
    /// until they are listed.
    public let done: Int
    public let total: Int
    /// failed are the conversations that could not be imported.
    public let failed: Int

    /// line is what to show of progress: the progress while the import runs, and after it only what
    /// went wrong, since a toggle that stays on already says an import went through. An import the
    /// user stopped, or that the service stopped to take up again when it starts, shows nothing.
    public static func of(_ progress: Hubloo_V1_ImportProgress?) -> ImportLine? {
        guard let progress else { return nil }
        let status: ActivityStatus
        if progress.running {
            status = .working
        } else if !progress.error.isEmpty, !resumedErrors.contains(progress.error) {
            status = .failed
        } else if progress.failed > 0, progress.error.isEmpty {
            status = .done
        } else {
            return nil
        }
        return ImportLine(
            status: status, done: Int(progress.done), total: Int(progress.total), failed: Int(progress.failed))
    }

    /// resumedErrors are the codes of an import stopped on purpose: by the user, or by the service
    /// closing, which takes the import up again when it starts.
    static let resumedErrors: Set<String> = ["CANCELLED", "IMPORTER_CLOSED"]
}

/// ImportFailure is a call about the import that failed.
public enum ImportFailure: Equatable, Sendable {
    /// read: the settings could not be read.
    case read
    /// change: the settings could not be changed.
    case change

    /// message says what failed, on hover of the alert icon.
    public var message: String {
        switch self {
        case .read: String(localized: "The import settings could not be read", bundle: #bundle)
        case .change: String(localized: "The setting could not be changed", bundle: #bundle)
        }
    }
}

/// HistoryImportModel drives the import options of the machines in the settings: it reads them
/// from the store, sends their changes through it, and remembers what failed, by machine.
@MainActor @Observable
public final class HistoryImportModel {
    /// failures are the calls that failed, by machine id, until one succeeds.
    public private(set) var failures: [String: ImportFailure] = [:]

    /// HistoryImportModel starts with nothing failed.
    public init() {}

    /// load reads the import settings and progress of machineID.
    public func load(_ machineID: String, in store: Store) async {
        do {
            try await store.loadImport(of: machineID)
            failures[machineID] = nil
        } catch is CancellationError {
            return
        } catch {
            failures[machineID] = .read
        }
    }

    /// setImportExisting asks for the existing conversations of machineID, which starts their
    /// import, or no longer does, which stops it.
    public func setImportExisting(_ isOn: Bool, on machineID: String, in store: Store) async {
        await change(machineID) { try await store.updateImport(of: machineID, importExisting: isOn) }
    }

    /// setAutoImport turns the import of the new conversations of machineID on or off.
    public func setAutoImport(_ isOn: Bool, on machineID: String, in store: Store) async {
        await change(machineID) { try await store.updateImport(of: machineID, autoImport: isOn) }
    }

    /// line is the progress line of the import of machineID.
    public func line(of machineID: String, in store: Store) -> ImportLine? {
        ImportLine.of(store.importProgress(of: machineID))
    }

    private func change(_ machineID: String, _ call: () async throws -> Void) async {
        do {
            try await call()
            failures[machineID] = nil
        } catch {
            failures[machineID] = .change
        }
    }
}
