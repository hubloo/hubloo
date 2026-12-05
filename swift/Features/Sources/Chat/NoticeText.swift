import Foundation
import Kit

/// NoticeText writes the line of a notice of the service in the language of the user: the service
/// says what happened by a kind, and the text it gives is the line of a notice without one, or of a
/// kind newer than the app. An agent started again goes on with the turn a restart cut, or, when
/// it cannot, is given the messages still queued: either way its line asks the user nothing.
enum NoticeText {
    static func line(of notice: Hubloo_V1_Notice) -> String {
        switch notice.kind {
        case .apiError:
            apiErrorLine(of: notice.apiError)
        case .claudeNotFound, .claudeTooOld, .startFailed, .conversationNotFound, .worksiteUnavailable:
            startLine(of: notice.kind)
        case .resumedAfterCrash, .resumedAfterRestart, .continuedAfterCrash, .continuedAfterRestart, .questionLost,
            .failed, .lost, .folderMissing:
            runLine(of: notice.kind)
        case .worksiteDeclined, .worksiteRenewed, .worksiteFromOrigin:
            worksiteLine(of: notice)
        case .compacted:
            compactionTitle(idle: notice.idle)
        case .unspecified, .UNRECOGNIZED:
            notice.text
        }
    }

    /// The title of the mark of a compaction, which opens the summary the agent wrote.
    static var compactedLine: String { String(localized: "Conversation compacted", bundle: #bundle) }

    /// The title of the mark of a compaction; one the service had the agent make while it was idle
    /// says why it came while nobody asked.
    static func compactionTitle(idle: Bool) -> String {
        idle ? String(localized: "Compacted while idle, before the cache expired", bundle: #bundle) : compactedLine
    }

    /// The line of an agent that could not start, and why.
    private static func startLine(of kind: Hubloo_V1_NoticeKind) -> String {
        switch kind {
        case .claudeNotFound:
            String(localized: "Claude Code isn’t installed on this machine: the agent can’t start.", bundle: #bundle)
        case .claudeTooOld:
            String(localized: "Claude Code is too old on this machine: update it to start the agent.", bundle: #bundle)
        case .conversationNotFound:
            String(
                localized:
                    "Conversation not found: Claude Code can’t find its history, so the agent can’t resume this session.",
                bundle: #bundle)
        case .worksiteUnavailable:
            String(
                localized:
                    "Colony couldn’t prepare the environment again and its folder is gone: the agent can’t start.",
                bundle: #bundle)
        case .startFailed:
            String(localized: "The agent couldn’t start.", bundle: #bundle)
        // line(of:) writes the others elsewhere.
        case .resumedAfterCrash, .resumedAfterRestart, .continuedAfterCrash, .continuedAfterRestart, .questionLost,
            .failed, .lost, .folderMissing, .apiError, .compacted, .worksiteDeclined, .worksiteRenewed,
            .worksiteFromOrigin, .unspecified, .UNRECOGNIZED:
            ""
        }
    }

    /// The line of what happened to an agent that ran.
    private static func runLine(of kind: Hubloo_V1_NoticeKind) -> String {
        switch kind {
        case .resumedAfterCrash:
            String(
                localized:
                    "The agent stopped unexpectedly and was restarted, but its turn was cut short and won’t resume.",
                bundle: #bundle)
        case .resumedAfterRestart:
            String(
                localized:
                    "The service restarted while the agent was working: the agent was restarted, but its turn was cut short and won’t resume.",
                bundle: #bundle)
        case .continuedAfterCrash:
            String(
                localized: "The agent stopped unexpectedly and was restarted: it picks up its turn where it left off.",
                bundle: #bundle)
        case .continuedAfterRestart:
            String(
                localized:
                    "The service restarted while the agent was working: the agent was restarted and picks up its turn where it left off.",
                bundle: #bundle)
        case .questionLost:
            String(
                localized:
                    "The service restarted while the agent was waiting for your answer: its question is lost, send your message again to continue.",
                bundle: #bundle)
        case .lost:
            String(
                localized: "The agent stopped too many times in a row: it won’t be restarted again.", bundle: #bundle)
        case .folderMissing:
            String(
                localized:
                    "The session’s folder no longer exists: the agent is still running, but what it does there may fail.",
                bundle: #bundle)
        case .failed:
            String(localized: "The agent failed while working.", bundle: #bundle)
        // line(of:) writes the others elsewhere.
        case .claudeNotFound, .claudeTooOld, .startFailed, .conversationNotFound, .apiError, .compacted,
            .worksiteDeclined, .worksiteRenewed, .worksiteFromOrigin, .worksiteUnavailable, .unspecified,
            .UNRECOGNIZED:
            ""
        }
    }

    /// The line of where the agent works when its worksite is not the one it was meant to get, named
    /// after Colony, the one provider of worksites, and the environment it prepares. A worksite
    /// declined names the code of why, which the service gives in place of the text of the provider:
    /// the notice does not tell a new session left in its folder from one left in its environment as
    /// it was, so the line says both.
    private static func worksiteLine(of notice: Hubloo_V1_Notice) -> String {
        switch notice.kind {
        case .worksiteDeclined where notice.code.isEmpty:
            String(
                localized:
                    "Colony couldn’t prepare the environment: the agent works in the session’s folder, or in the environment as it was left.",
                bundle: #bundle)
        case .worksiteDeclined:
            String(
                localized:
                    "Colony couldn’t prepare the environment (\(notice.code)): the agent works in the session’s folder, or in the environment as it was left.",
                bundle: #bundle)
        case .worksiteRenewed:
            String(
                localized:
                    "The session’s environment and its branch were gone: the agent works in a new one, from the default branch.",
                bundle: #bundle)
        case .worksiteFromOrigin:
            String(
                localized:
                    "This copy starts from its source’s branch on origin: what the source didn’t push isn’t in it.",
                bundle: #bundle)
        // line(of:) writes the others elsewhere.
        case .resumedAfterCrash, .resumedAfterRestart, .continuedAfterCrash, .continuedAfterRestart, .questionLost,
            .failed, .lost, .folderMissing, .claudeNotFound, .claudeTooOld, .startFailed, .conversationNotFound,
            .worksiteUnavailable, .apiError, .compacted, .unspecified, .UNRECOGNIZED:
            ""
        }
    }

    /// The line of a turn that ended on a failure of the API: what failed, and what to do.
    private static func apiErrorLine(of kind: Hubloo_V1_ApiErrorKind) -> String {
        switch kind {
        case .network:
            String(
                localized: "The API can’t be reached: check your connection, then send your message again.",
                bundle: #bundle)
        case .authentication:
            String(
                localized:
                    "The API refused the authentication: check your key or your account, then send your message again.",
                bundle: #bundle)
        case .rateLimit:
            String(
                localized: "Too many requests sent to the API: wait a moment, then send your message again.",
                bundle: #bundle)
        case .overloaded:
            String(localized: "The API is overloaded: send your message again in a few moments.", bundle: #bundle)
        case .server:
            String(
                localized: "The API hit an error on its side: send your message again in a few moments.",
                bundle: #bundle)
        case .promptTooLong:
            String(
                localized: "The conversation is too long: run /compact, then send your message again.", bundle: #bundle)
        case .billing:
            String(
                localized: "Not enough credit on the API account: top it up, then send your message again.",
                bundle: #bundle)
        case .modelNotFound:
            String(
                localized:
                    "The API doesn’t know this model or doesn’t give you access to it: pick another one, then send your message again.",
                bundle: #bundle)
        case .unspecified, .UNRECOGNIZED:
            String(localized: "The API returned an error: the turn stopped.", bundle: #bundle)
        }
    }
}
