import Kit

/// NoticeText writes the line of a notice of the service in the language of the user: the service
/// says what happened by a kind, and only a notice without one carries its own text. A restart never
/// continues the turn it cut, but gives the agent the messages still queued, so its line asks the
/// user nothing.
enum NoticeText {
    static func line(of notice: Hubloo_V1_Notice) -> String {
        switch notice.kind {
        case .apiError:
            apiErrorLine(of: notice.apiError)
        case .claudeNotFound, .claudeTooOld, .startFailed, .conversationNotFound:
            startLine(of: notice.kind)
        case .resumedAfterCrash, .resumedAfterRestart, .questionLost, .failed, .lost, .folderMissing:
            runLine(of: notice.kind)
        case .compacted:
            compactedLine
        case .unspecified, .UNRECOGNIZED:
            notice.text
        }
    }

    /// The title of the mark of a compaction, which opens the summary the agent wrote.
    static let compactedLine = "Conversation compactée"

    /// The line of an agent that could not start, and why.
    private static func startLine(of kind: Hubloo_V1_NoticeKind) -> String {
        switch kind {
        case .claudeNotFound:
            "Claude Code est introuvable sur cette machine : l’agent ne peut pas démarrer."
        case .claudeTooOld:
            "Claude Code est trop ancien sur cette machine : mets-le à jour pour démarrer l’agent."
        case .conversationNotFound:
            "Conversation introuvable : Claude Code ne retrouve pas son historique, l’agent ne peut pas reprendre cette session."
        case .startFailed:
            "L’agent n’a pas pu démarrer."
        // line(of:) writes the others elsewhere.
        case .resumedAfterCrash, .resumedAfterRestart, .questionLost, .failed, .lost, .folderMissing, .apiError,
            .compacted, .unspecified, .UNRECOGNIZED:
            ""
        }
    }

    /// The line of what happened to an agent that ran.
    private static func runLine(of kind: Hubloo_V1_NoticeKind) -> String {
        switch kind {
        case .resumedAfterCrash:
            "L’agent s’est arrêté de façon inattendue et a été relancé, mais son tour en cours a été interrompu sans reprendre."
        case .resumedAfterRestart:
            "Le service a redémarré pendant que l’agent travaillait : il a été relancé, mais son tour en cours a été interrompu sans reprendre."
        case .questionLost:
            "Le service a redémarré pendant que l’agent attendait ta réponse : sa question est perdue, renvoie ton message pour continuer."
        case .lost:
            "L’agent s’est arrêté trop de fois de suite : il n’est plus relancé."
        case .folderMissing:
            "Le dossier de la session n’existe plus : l’agent tourne encore, mais ce qu’il y fait risque d’échouer."
        case .failed:
            "L’agent a échoué pendant son travail."
        // line(of:) writes the others elsewhere.
        case .claudeNotFound, .claudeTooOld, .startFailed, .conversationNotFound, .apiError, .compacted,
            .unspecified, .UNRECOGNIZED:
            ""
        }
    }

    /// The line of a turn that ended on a failure of the API: what failed, and what to do.
    private static func apiErrorLine(of kind: Hubloo_V1_ApiErrorKind) -> String {
        switch kind {
        case .network:
            "L’API est injoignable : vérifie ta connexion, puis renvoie ton message."
        case .authentication:
            "L’API a refusé l’authentification : vérifie ta clé ou ton compte, puis renvoie ton message."
        case .rateLimit:
            "Trop de requêtes envoyées à l’API : attends un peu, puis renvoie ton message."
        case .overloaded:
            "L’API est surchargée : renvoie ton message dans quelques instants."
        case .server:
            "L’API a rencontré une erreur de son côté : renvoie ton message dans quelques instants."
        case .promptTooLong:
            "La conversation est trop longue : lance /compact puis renvoie ton message."
        case .billing:
            "Crédit insuffisant sur le compte de l’API : recharge-le, puis renvoie ton message."
        case .modelNotFound:
            "L’API ne connaît pas ce modèle ou ne te l’ouvre pas : choisis-en un autre, puis renvoie ton message."
        case .unspecified, .UNRECOGNIZED:
            "L’API a renvoyé une erreur : le tour s’est arrêté."
        }
    }
}
