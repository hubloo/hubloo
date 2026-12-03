import FeatureCore
import Foundation
import Kit
import Observation

/// DirectoryFailure is why a directory of a machine could not be listed, told by the status its
/// service answered (docs/remote.md, Errors of the routes), with the name of the directory asked for.
public enum DirectoryFailure: Sendable, Equatable {
    /// The path is not a directory, or not an absolute and clean path: 400.
    case notADirectory(String)
    /// Nothing stands at the path: 404.
    case missing(String)
    /// The account of the service cannot read it: 403.
    case unreadable(String)
    /// The machine did not answer, or answered anything else.
    case unreachable

    /// The failure an error of the listing of the directory named name stands for.
    public init(_ error: any Error, name: String) {
        switch (error as? APIError)?.status {
        case 400: self = .notADirectory(name)
        case 403: self = .unreadable(name)
        case 404: self = .missing(name)
        default: self = .unreachable
        }
    }

    /// canRetry says asking again may help: the machine did not answer. What it refused it refuses
    /// again.
    public var canRetry: Bool { self == .unreachable }

    /// What the browser says of it.
    public var text: String {
        switch self {
        case .notADirectory(let name): String(localized: "“\(name)” isn’t a folder", bundle: #bundle)
        case .missing(let name): String(localized: "“\(name)” doesn’t exist", bundle: #bundle)
        case .unreadable(let name): String(localized: "“\(name)” can’t be read", bundle: #bundle)
        case .unreachable: String(localized: "The machine didn’t answer", bundle: #bundle)
        }
    }
}

/// DirectoryBrowserModel browses the disk of a machine the file panel of the Mac does not reach,
/// through the directories its service lists: it starts at the home of the account of the service,
/// goes into a directory and back up, and chooses the one it shows. One listing runs at a time: a new
/// one cancels the one under way, and so does the browser leaving the screen.
@MainActor @Observable
public final class DirectoryBrowserModel {
    /// Lister lists the directories inside a path of the machine, the home for an empty one.
    public typealias Lister = @MainActor (String) async throws -> Hubloo_V1_ListDirectoriesResponse

    /// path is the directory shown, as the service named it; nil before its first answer.
    public private(set) var path: String?
    /// directories are the directories inside it, by name.
    public private(set) var directories: [Hubloo_V1_Directory] = []
    /// home is the home of the account of the service, once it named it.
    public private(set) var home: String?
    /// isLoading says a listing is on its way.
    public private(set) var isLoading = false
    /// failure is why the last listing failed, nil when it did not: the directory shown stays.
    public private(set) var failure: DirectoryFailure?

    @ObservationIgnored private let list: Lister
    /// The path the listing that failed asked for, which retry asks again.
    @ObservationIgnored private var failedPath: String?
    /// The number of the latest listing: the answer of an earlier one comes too late to show.
    @ObservationIgnored private var latest = 0
    /// The listing under way, which the next one, or the browser leaving the screen, cancels.
    @ObservationIgnored private var current: Task<Void, Never>?

    /// DirectoryBrowserModel lists the directories of a machine with list.
    public init(list: @escaping Lister) {
        self.list = list
    }

    /// parent is the directory that holds the one shown, nil at the root or before the first answer.
    public var parent: String? {
        guard let path, path != "/" else { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    /// name is the name of the directory shown, the path itself at the root.
    public var name: String? {
        path.map { FolderIndex.name(ofFolder: $0) ?? $0 }
    }

    /// start lists the home, unless the browser shows a directory already.
    public func start() async {
        guard path == nil, !isLoading else { return }
        await load("")
    }

    /// open lists directory.
    public func open(_ directory: Hubloo_V1_Directory) async {
        await load(directory.path)
    }

    /// up lists the directory that holds the one shown.
    public func up() async {
        guard let parent else { return }
        await load(parent)
    }

    /// retry asks again for what the listing that failed asked for.
    public func retry() async {
        await load(failedPath ?? path ?? "")
    }

    /// cancel gives up the listing under way, as the browser leaves the screen: it fails nowhere.
    public func cancel() {
        current?.cancel()
    }

    /// load lists target, the home when empty, cancelling the listing under way. Only the answer of
    /// the latest listing shows, so a slow answer never replaces a later one; a failure keeps the
    /// directory shown.
    private func load(_ target: String) async {
        current?.cancel()
        latest += 1
        let number = latest
        isLoading = true
        failure = nil
        let task = Task { await self.list(target, number: number) }
        current = task
        await task.value
    }

    private func list(_ target: String, number: Int) async {
        do {
            let answer = try await list(target)
            guard number == latest else { return }
            path = answer.path
            directories = answer.directories
            if target.isEmpty { home = answer.path }
            failedPath = nil
        } catch {
            guard number == latest else { return }
            // A listing given up, as a newer one starts or the browser leaves, failed nowhere.
            if !(error is CancellationError), !Task.isCancelled {
                failure = DirectoryFailure(
                    error, name: target.isEmpty ? "~" : FolderIndex.name(ofFolder: target) ?? target)
                failedPath = target
            }
        }
        if number == latest { isLoading = false }
    }
}
