import Foundation
import Kit

/// ReadTracking decides when a session the window shows is recorded as seen, alone or beside the
/// other chats of its group: whenever it holds something unread while the window is in front, be it
/// when it shows, when it appears in the store after being opened, or when the agent writes to it
/// while the user watches.
public enum ReadTracking {
    /// Trigger is what the decision depends on; the window marks the session again each time it
    /// changes.
    public struct Trigger: Hashable, Sendable {
        /// sessionID is the session shown, nil on the new session.
        public var sessionID: String?
        /// isUnread tells the store holds the session and has it unread.
        public var isUnread: Bool
        /// isWindowActive tells the window is in front.
        public var isWindowActive: Bool

        /// Trigger describes the session shown and the window.
        public init(sessionID: String?, isUnread: Bool, isWindowActive: Bool) {
            self.sessionID = sessionID
            self.isUnread = isUnread
            self.isWindowActive = isWindowActive
        }

        /// needsMarking says the session shown has something unread that the user sees.
        public var needsMarking: Bool {
            sessionID != nil && isUnread && isWindowActive
        }
    }

    /// retryDelays are the waits between the attempts to mark a session read: a service that blinks
    /// would otherwise leave the dot on a session the user has seen.
    public static let retryDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]

    /// markRead runs mark, and again after each of delays while it fails, until it succeeds or the
    /// task is cancelled: the window cancels it when the session or its state changes.
    public static func markRead(
        isolation: isolated (any Actor)? = #isolation, delays: [Duration] = retryDelays,
        sleep: @Sendable (Duration) async throws -> Void = SystemClock.sleep,
        mark: () async throws -> Void
    ) async {
        for delay in [Duration.zero] + delays {
            do {
                if delay > .zero { try await sleep(delay) }
                try await mark()
                return
            } catch {
                if Task.isCancelled { return }
            }
        }
    }
}

/// ViewTracking tells the service which sessions the window shows, alone or side by side: the
/// service brings the inspector of each up to date as soon as it is shown, the context its last turn left and the limits of the account
/// included, before any message is sent.
public enum ViewTracking {
    /// Trigger is what the telling depends on; the window tells the service again each time it
    /// changes.
    public struct Trigger: Hashable, Sendable {
        /// sessionID is the session shown, nil on the new session.
        public var sessionID: String?
        /// isReachable tells the store holds the session and its machine is connected.
        public var isReachable: Bool

        /// Trigger describes the session shown and its machine.
        public init(sessionID: String?, isReachable: Bool) {
            self.sessionID = sessionID
            self.isReachable = isReachable
        }

        /// viewedSessionID is the session to tell the service about: the one shown, once it can be
        /// reached.
        public var viewedSessionID: String? {
            isReachable ? sessionID : nil
        }
    }

    /// show runs view with true, waits until the task is cancelled, then runs view with false: the
    /// window cancels it when the session leaves. A failure is left alone, the next change of the
    /// trigger telling the service again.
    public static func show(
        isolation: isolated (any Actor)? = #isolation,
        until wait: @Sendable () async -> Void = { while (try? await Task.sleep(for: .seconds(3600))) != nil {} },
        view: @escaping @Sendable (Bool) async throws -> Void
    ) async {
        try? await view(true)
        await wait()
        // The task is cancelled: the call that says the session left runs in a task of its own.
        await Task { try? await view(false) }.value
    }
}
