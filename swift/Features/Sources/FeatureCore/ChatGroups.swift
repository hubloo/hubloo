import Foundation

/// ChatGroup is several sessions shown side by side in the centre of the window, from left to
/// right, one of them active: the one the inspector, the shortcuts and the Session menu follow. The
/// sidebar shows it as one row, and a click opens it as it was left.
public struct ChatGroup: Codable, Hashable, Sendable, Identifiable {
    /// id names the group, so a row of the sidebar keeps it whatever its sessions.
    public let id: String
    /// sessionIDs are its sessions, from left to right: two at least.
    public internal(set) var sessionIDs: [String]
    /// activeSessionID is the session of the group that is active, one of sessionIDs.
    public internal(set) var activeSessionID: String

    /// ChatGroup holds sessionIDs from left to right, active the active one, the first when active
    /// is not among them.
    public init(id: String, sessionIDs: [String], active: String? = nil) {
        self.id = id
        self.sessionIDs = sessionIDs
        activeSessionID = active.flatMap { sessionIDs.contains($0) ? $0 : nil } ?? sessionIDs.first ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case id, sessionIDs, activeSessionID
    }

    /// init(from:) reads a group whose active chat is missing as one whose first chat is active.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            sessionIDs: try container.decode([String].self, forKey: .sessionIDs),
            active: try container.decodeIfPresent(String.self, forKey: .activeSessionID))
    }

    /// contains says the session sessionID is one of the group.
    public func contains(_ sessionID: String) -> Bool {
        sessionIDs.contains(sessionID)
    }

    /// neighbour is the session of the group that takes the place of sessionID once it leaves: the
    /// one to its left, else the one to its right; nil when the group lacks it or holds nothing else.
    public func neighbour(of sessionID: String) -> String? {
        guard let index = sessionIDs.firstIndex(of: sessionID) else { return nil }
        if index > 0 { return sessionIDs[index - 1] }
        return sessionIDs.count > 1 ? sessionIDs[1] : nil
    }

    /// adjacent is the session of the group before or after sessionID, as ⌘⌥← and ⌘⌥→ move the
    /// active chat; nil at an end or when the group lacks it.
    public func adjacent(to sessionID: String, _ direction: ChatGroups.Direction) -> String? {
        guard let index = sessionIDs.firstIndex(of: sessionID) else { return nil }
        let next = direction == .previous ? index - 1 : index + 1
        return sessionIDs.indices.contains(next) ? sessionIDs[next] : nil
    }
}

/// ChatGroups are the groups of chats of the window, kept on this Mac between launches. A session
/// belongs to one group at most, and a group holds two sessions at least: a group left with one
/// session dissolves, the session staying alone in the sidebar. No change of a group ever stops an
/// agent: it only says what the window shows side by side.
public struct ChatGroups: Codable, Equatable, Sendable {
    /// Side is the half of a chat a session lands on: before it or after it.
    public enum Side: String, Codable, Sendable {
        case leading
        case trailing
    }

    /// Direction is a step from the active chat to its neighbour.
    public enum Direction: Sendable {
        case previous
        case next
    }

    /// Placement is what placing a session beside a chat does, as the drop zone announces it.
    public enum Placement: Equatable, Sendable {
        /// The chat is alone: the two form a new group.
        case create
        /// The chat is in a group the session is not in: the session joins it.
        case add
        /// The session is already in the group of the chat: it moves beside the chat.
        case move
        /// Nothing changes: the session is the chat itself, or already stands on that side of it.
        case none

        /// joins says the session came into a group, forming it or growing it: a move within a group
        /// changes no one in it.
        public var joins: Bool {
            self == .create || self == .add
        }
    }

    /// groups are the groups, in the order they were made.
    public private(set) var groups: [ChatGroup]

    /// ChatGroups holds groups, each session in the first group that names it, each id to the first
    /// group that bears it, the groups left with fewer than two sessions dropped.
    public init(_ groups: [ChatGroup] = []) {
        self.groups = []
        var seen: Set<String> = []
        var ids: Set<String> = []
        for var group in groups where !ids.contains(group.id) {
            group.sessionIDs = group.sessionIDs.filter { !$0.isEmpty && seen.insert($0).inserted }
            guard group.sessionIDs.count > 1 else { continue }
            if !group.contains(group.activeSessionID) { group.activeSessionID = group.sessionIDs[0] }
            ids.insert(group.id)
            self.groups.append(group)
        }
    }

    /// init(from:) reads each group on its own, as ChatGroups(_:) keeps them: a group stored broken
    /// never shows, and leaves the others be.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let stored = try container.decodeIfPresent([StoredGroup].self, forKey: .groups) ?? []
        self.init(stored.compactMap(\.group))
    }

    /// StoredGroup is a group as stored, nil when it cannot be read.
    private struct StoredGroup: Decodable {
        let group: ChatGroup?

        init(from decoder: any Decoder) throws {
            group = try? ChatGroup(from: decoder)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case groups
    }

    /// isEmpty says there is no group.
    public var isEmpty: Bool { groups.isEmpty }

    /// sessionIDs are the sessions of every group.
    public var sessionIDs: Set<String> {
        Set(groups.flatMap(\.sessionIDs))
    }

    /// group returns the group of the session sessionID, nil when it is alone.
    public func group(of sessionID: String) -> ChatGroup? {
        groups.first { $0.contains(sessionID) }
    }

    /// group returns the group named id.
    public func group(id: String) -> ChatGroup? {
        groups.first { $0.id == id }
    }

    /// placement says what place(_:beside:side:makeID:) would do.
    public func placement(of sessionID: String, beside target: String, side: Side) -> Placement {
        guard sessionID != target else { return .none }
        guard let group = group(of: target) else { return .create }
        guard let source = group.sessionIDs.firstIndex(of: sessionID),
            let destination = group.sessionIDs.firstIndex(of: target)
        else { return .add }
        let alreadyThere = side == .leading ? source == destination - 1 : source == destination + 1
        return alreadyThere ? .none : .move
    }

    /// count is how many chats the window shows side by side once sessionID is placed beside
    /// target: the chats of the group of target, the session joining it, or two when target is
    /// alone.
    public func count(placing sessionID: String, beside target: String) -> Int {
        guard sessionID != target else { return group(of: target)?.sessionIDs.count ?? 1 }
        guard let group = group(of: target) else { return 2 }
        return group.sessionIDs.count + (group.contains(sessionID) ? 0 : 1)
    }

    /// place puts the session sessionID on side of the chat target and makes it the active chat: it
    /// forms a group with target alone, joins the group of target, leaving its own, or moves within
    /// it. makeID names a group it forms. It returns what it did.
    @discardableResult
    public mutating func place(
        _ sessionID: String, beside target: String, side: Side, makeID: () -> String = ChatGroups.newID
    ) -> Placement {
        let placement = placement(of: sessionID, beside: target, side: side)
        switch placement {
        case .none:
            return .none
        case .create:
            remove(sessionID)
            let ids = side == .leading ? [sessionID, target] : [target, sessionID]
            groups.append(ChatGroup(id: makeID(), sessionIDs: ids, active: sessionID))
        case .add, .move:
            if placement == .add { remove(sessionID) }
            guard let index = groups.firstIndex(where: { $0.contains(target) }) else { return .none }
            var ids = groups[index].sessionIDs.filter { $0 != sessionID }
            let slot = (ids.firstIndex(of: target) ?? ids.count) + (side == .trailing ? 1 : 0)
            ids.insert(sessionID, at: slot)
            groups[index].sessionIDs = ids
            groups[index].activeSessionID = sessionID
        }
        return placement
    }

    /// activate makes the session sessionID the active chat of its group, which a click on the
    /// group opens again; nothing for a session alone.
    public mutating func activate(_ sessionID: String) {
        guard let index = groups.firstIndex(where: { $0.contains(sessionID) }),
            groups[index].activeSessionID != sessionID
        else { return }
        groups[index].activeSessionID = sessionID
    }

    /// remove takes the session sessionID out of its group, which dissolves once one session is
    /// left; the session goes on alone. An active chat that leaves gives its place to its
    /// neighbour.
    public mutating func remove(_ sessionID: String) {
        guard let index = groups.firstIndex(where: { $0.contains(sessionID) }) else { return }
        var group = groups[index]
        if group.activeSessionID == sessionID, let neighbour = group.neighbour(of: sessionID) {
            group.activeSessionID = neighbour
        }
        group.sessionIDs.removeAll { $0 == sessionID }
        if group.sessionIDs.count > 1 {
            groups[index] = group
        } else {
            groups.remove(at: index)
        }
    }

    /// remove takes every session of sessionIDs out of its group.
    public mutating func remove(_ sessionIDs: some Sequence<String>) {
        for sessionID in sessionIDs { remove(sessionID) }
    }

    /// dissolve undoes the group id: each of its sessions goes on alone.
    public mutating func dissolve(_ id: String) {
        groups.removeAll { $0.id == id }
    }

    /// newID names a new group.
    public static func newID() -> String {
        "grp_" + UUID().uuidString.lowercased()
    }
}
