package card

import (
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

// MaxActionLabelLength is the most characters an action label holds.
const MaxActionLabelLength = 24

// refusalWords are the words, folded of case and accents, that name a refusal, a negation or a
// deferral in English and French. A label holding one would read as a button that declines.
var refusalWords = map[string]bool{
	"cancel": true, "refuse": true, "decline": true, "deny": true, "reject": true, "no": true,
	"stop": true, "abort": true, "dismiss": true, "close": true,
	"annuler": true, "refuser": true, "decliner": true, "rejeter": true, "non": true,
	"arreter": true, "fermer": true, "ignorer": true,
	"not": true, "don": true, "dont": true, "ne": true, "pas": true, "back": true, "skip": true,
	"later": true, "keep": true, "wait": true, "undo": true,
	"retour": true, "garder": true, "attendre": true, "passer": true, "plus": true, "tard": true,
	"revenir": true,
}

// ActionLabel is the helper every asking element checks the text of a button that acts with. The
// agent is the party an approval gates, so it must not be able to dress an approving button as a
// refusal: the label is a short verb phrase naming the action, in Latin letters, and it holds none
// of the words that refuse, negate or defer. It returns the label trimmed and in NFC. The errors
// wrap agenttools.ErrInvalidInput, name field and never quote the label.
func ActionLabel(field, value string) (string, error) {
	label, err := Required(field, norm.NFC.String(strings.TrimSpace(value)), MaxActionLabelLength)
	if err != nil {
		return "", err
	}
	for _, r := range label {
		if !allowedInLabel(r) {
			return "", Invalid("the %s holds a character other than Latin letters, digits, spaces and ' - . &", field)
		}
	}
	for _, word := range words(label) {
		if refusalWords[word] {
			return "", Invalid("the %s reads as a refusal, a negation or a deferral, but it labels the button "+
				"that acts: name the action instead, such as Delete database", field)
		}
	}
	return label, nil
}

// allowedInLabel tells whether r may appear in an action label: a Latin letter with its accents
// (Latin-1, Latin Extended-A and B, Latin Extended Additional), an ASCII digit, a space, or one of
// ' - . &. Letters of other scripts that look Latin, format characters and combining marks that
// survive NFC are all outside it.
func allowedInLabel(r rune) bool {
	switch {
	case r == ' ', r == '\'', r == '-', r == '.', r == '&':
		return true
	case r >= '0' && r <= '9':
		return true
	case !unicode.IsLetter(r):
		return false
	}
	return r <= 0x24F || (r >= 0x1E00 && r <= 0x1EFF)
}

// words returns the words of s in lower case, without accents.
func words(s string) []string {
	folded := strings.Map(func(r rune) rune {
		if unicode.Is(unicode.Mn, r) {
			return -1
		}
		return unicode.ToLower(r)
	}, norm.NFD.String(s))
	return strings.FieldsFunc(folded, func(r rune) bool { return !unicode.IsLetter(r) })
}
