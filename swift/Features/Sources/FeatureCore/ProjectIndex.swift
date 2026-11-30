import DesignSystem
import Foundation
import Kit

/// ProjectGroup is a project and the sessions working in it.
public struct ProjectGroup: Identifiable, Sendable, Equatable {
    /// id is the folder of the project, which identifies it.
    public let id: String
    /// name is the name of the folder.
    public let name: String
    /// sessions are its sessions, the most recently changed first.
    public let sessions: [Hubloo_V1_Session]

    /// lastActivity is when one of its sessions last changed.
    public var lastActivity: Date { sessions.map(\.lastChange).max() ?? .distantPast }

    /// creation is when its first session was created.
    public var creation: Date { sessions.map(\.creation).min() ?? .distantPast }

    /// status is the most important state among its sessions: something to read first, then a
    /// failure, then work in progress, then a finished session.
    public var status: ActivityStatus? {
        let statuses = Set(sessions.compactMap(SessionPresentation.status(of:)))
        return [ActivityStatus.unread, .failed, .working, .done].first { statuses.contains($0) }
    }

    /// summary is the block of the project in the sidebar at now.
    public func summary(now: Date) -> ProjectSummary {
        ProjectSummary(
            id: id, name: name, age: Format.age(of: lastActivity, now: now), status: status,
            sessionCount: sessions.count)
    }
}

/// ProjectIndex groups the sessions into projects. The services do not describe the projects yet, so
/// a project is the folder its sessions work in; it carries no remote, and shows as "local".
public enum ProjectIndex {
    /// projects groups sessions by folder, the most recently active project first.
    public static func projects(from sessions: [Hubloo_V1_Session]) -> [ProjectGroup] {
        Dictionary(grouping: sessions.filter { !$0.cwd.isEmpty }, by: { key(ofFolder: $0.cwd) })
            .map { key, sessions in
                ProjectGroup(
                    id: key, name: name(ofFolder: key) ?? key,
                    sessions: sessions.sorted { $0.lastChange > $1.lastChange })
            }
            .sorted { lhs, rhs in
                lhs.lastActivity != rhs.lastActivity ? lhs.lastActivity > rhs.lastActivity : lhs.id < rhs.id
            }
    }

    /// key is the key of the project of the folder path: the path without its trailing slash.
    public static func key(ofFolder path: String) -> String {
        var key = path
        while key.count > 1 && key.hasSuffix("/") { key.removeLast() }
        return key
    }

    /// name is the name of the project of the folder path, nil for no folder.
    public static func name(ofFolder path: String) -> String? {
        let key = key(ofFolder: path)
        guard !key.isEmpty else { return nil }
        return key == "/" ? "/" : (key as NSString).lastPathComponent
    }
}

/// PathDisplay writes a path the way the user reads it.
public enum PathDisplay {
    /// abbreviated replaces the home folder at the start of path with "~".
    public static func abbreviated(_ path: String, home: String = NSHomeDirectory()) -> String {
        guard !home.isEmpty, path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    /// parent is the abbreviated folder that holds path.
    public static func parent(of path: String, home: String = NSHomeDirectory()) -> String {
        abbreviated((ProjectIndex.key(ofFolder: path) as NSString).deletingLastPathComponent, home: home)
    }
}
