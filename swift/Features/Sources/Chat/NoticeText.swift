import Kit

/// NoticeText writes the line of a notice of the service in the language of the user: the service
/// says what happened by a kind, and only a notice without one carries its own text. A restart never
/// continues the turn it cut, but gives the agent the messages still queued, so its line asks the
/// user nothing.
enum NoticeText {
    static func line(of notice: Hubloo_V1_Notice) -> String {
        switch notice.kind {
        case .resumedAfterCrash:
            "L’agent s’est arrêté de façon inattendue et a été relancé, mais son tour en cours a été interrompu sans reprendre."
        case .resumedAfterRestart:
            "Le service a redémarré pendant que l’agent travaillait : il a été relancé, mais son tour en cours a été interrompu sans reprendre."
        case .questionLost:
            "Le service a redémarré pendant que l’agent attendait ta réponse : sa question est perdue, renvoie ton message pour continuer."
        case .claudeNotFound:
            "Claude Code est introuvable sur cette machine : l’agent ne peut pas démarrer."
        case .claudeTooOld:
            "Claude Code est trop ancien sur cette machine : mets-le à jour pour démarrer l’agent."
        case .startFailed:
            "L’agent n’a pas pu démarrer."
        case .failed:
            "L’agent a échoué pendant son travail."
        case .lost:
            "L’agent s’est arrêté trop de fois de suite : il n’est plus relancé."
        case .unspecified, .UNRECOGNIZED:
            notice.text
        }
    }
}
