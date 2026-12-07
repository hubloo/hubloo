import Foundation

/// CardActionLabel checks the text the agent gives a button of a card that acts, such as the button
/// that approves. The agent is the party the card gates, so it must not dress that button as a
/// refusal ("Cancel", "Plus tard") beside the real decline, nor hide one behind letters that only
/// look Latin or characters that do not show. The service refuses such a label with the same rule;
/// the app checks it again, for the cards stored before the service did. Every asking element reads
/// its labels through it.
public enum CardActionLabel {
    /// The most characters a label holds.
    public static let maximumLength = 24

    /// The words that refuse, negate or defer in English, French and German, in lower case and
    /// without their accents: a label holding one reads as a button that declines.
    static let refusals: Set<String> = [
        "cancel", "refuse", "decline", "deny", "reject", "no", "stop", "abort", "dismiss", "close", "not", "don",
        "dont", "back", "skip", "later", "keep", "wait", "undo", "never", "nope", "discard", "leave", "quit", "exit",
        "annuler", "refuser", "decliner", "rejeter", "non", "arreter", "fermer", "ferme", "fermez", "ignorer", "ne",
        "pas", "retour", "garder", "attendre", "passer", "plus", "tard", "revenir", "jamais", "laisse", "laisser",
        "laissez", "nein",
    ]

    /// The beginnings of the words that refuse in any of their forms, such as annulez, arrete or
    /// cancelled.
    static let refusalStems = ["annul", "refus", "declin", "rejet", "arret", "abandon", "ignor", "cancel"]

    /// The label, trimmed and composed, when it names an action as a button may: no longer than
    /// `maximumLength`, written in letters that are ASCII once stripped of their accents, ASCII
    /// digits, spaces and ' - . &, and holding no word of `refusals` nor one starting with a stem of
    /// `refusalStems`, whatever its case and accents. fallback otherwise, the label the element
    /// writes itself ("Approve").
    public static func checked(_ label: String?, fallback: String) -> String {
        let trimmed = self.trimmed(label ?? "").precomposedStringWithCanonicalMapping
        guard !trimmed.isEmpty, trimmed.count <= maximumLength, trimmed.unicodeScalars.allSatisfy(isAllowed),
            !words(of: trimmed).contains(where: isRefusal)
        else { return fallback }
        return trimmed
    }

    /// The label without the white space at its ends. Only white space: the white space of
    /// Foundation also takes a zero-width space, which must stay to be refused.
    private static func trimmed(_ label: String) -> String {
        let scalars = label.unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
            let last = scalars.lastIndex(where: { !$0.properties.isWhitespace })
        else { return "" }
        return String(scalars[first...last])
    }

    /// Whether a character may stand in a label: a letter that is ASCII once decomposed and
    /// stripped of its marks (é, ç, ô), an ASCII digit, a space or one of ' - . &. A letter with no
    /// such decomposition (ø, ł, ı, ſ, ß, µ), a letter of another script, a character that does not
    /// show and a mark left over once composed are all outside it, since each could spell a refusal
    /// the words would not read.
    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case " ", "'", "-", ".", "&", "0"..."9": return true
        default:
            guard isLetter(scalar) else { return false }
            let decomposed = String(scalar).decomposedStringWithCanonicalMapping.unicodeScalars
            guard let base = decomposed.first, base.isASCII, base.properties.isAlphabetic else { return false }
            return decomposed.dropFirst().allSatisfy { $0.properties.generalCategory == .nonspacingMark }
        }
    }

    private static func isRefusal(_ word: String) -> Bool {
        refusals.contains(word) || refusalStems.contains { word.hasPrefix($0) }
    }

    /// The words of a label, in lower case and without their accents, split at what is not a letter.
    static func words(of label: String) -> [String] {
        var words: [String] = []
        var word = String.UnicodeScalarView()
        for scalar in label.decomposedStringWithCanonicalMapping.unicodeScalars
        where scalar.properties.generalCategory != .nonspacingMark {
            if isLetter(scalar) {
                word.append(scalar)
            } else if !word.isEmpty {
                words.append(String(word).lowercased())
                word = String.UnicodeScalarView()
            }
        }
        if !word.isEmpty { words.append(String(word).lowercased()) }
        return words
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }
}
