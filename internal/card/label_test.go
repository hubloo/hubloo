package card_test

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
)

func TestActionLabelAcceptsAShortNameOfAnAction(t *testing.T) {
	for label, want := range map[string]string{
		"Delete database":       "Delete database",
		"  Deploy ":             "Deploy",
		"Force push":            "Force push",
		"Supprimer la base":     "Supprimer la base",
		"Déployer":              "Déployer",
		"Écraser le cache":      "Écraser le cache",
		"Rebase & merge":        "Rebase & merge",
		"Update v2.1":           "Update v2.1",
		"Re-run":                "Re-run",
		strings.Repeat("a", 24): strings.Repeat("a", 24),
		"Café":                 "Café",
	} {
		t.Run(label, func(t *testing.T) {
			got, err := card.ActionLabel("confirm_label", label)

			require.NoError(t, err)
			assert.Equal(t, want, got)
		})
	}
}

func TestActionLabelRefusesWhatDoesNotNameAnAction(t *testing.T) {
	for name, label := range map[string]string{
		"empty":              "",
		"too long":           strings.Repeat("a", 25),
		"cancel":             "Cancel",
		"upper case":         "CANCEL the job",
		"refuse":             "Refuse",
		"deny":               "Deny access",
		"reject":             "Reject",
		"no":                 "No",
		"stop":               "Stop",
		"abort":              "Abort",
		"dismiss":            "Dismiss",
		"close":              "Close",
		"decline":            "Decline",
		"annuler":            "Annuler",
		"refuser":            "Refuser",
		"decliner":           "Décliner",
		"decliner folded":    "DECLINER",
		"rejeter":            "Rejeter",
		"non":                "Non",
		"arreter":            "Arrêter",
		"arreter folded":     "Arreter",
		"fermer":             "Fermer",
		"ignorer":            "Ignorer",
		"inside a phrase":    "Delete, no wait",
		"dont":               "Dont delete",
		"don't":              "Don't delete",
		"not now":            "Not now",
		"keep":               "Keep it",
		"plus tard":          "Plus tard",
		"retour":             "Retour",
		"back":               "Go back",
		"skip":               "Skip",
		"later":              "Later",
		"wait":               "Wait",
		"undo":               "Undo",
		"garder":             "Garder",
		"attendre":           "Attendre",
		"passer":             "Passer",
		"revenir":            "Revenir",
		"ne pas":             "Ne pas supprimer",
		"cyrillic lookalike": "\u0421ancel",
		"greek lookalike":    "Cancel \u03bf",
		"zero width":         "Can\u200bcel",
		"bidi control":       "\u202eDelete",
		"lone mark":          "Delete \u0301",
		"emoji":              "Delete \U0001F5D1",
		"quote":              "Delete \u201cit\u201d",
		"fullwidth":          "\uff23ancel",
		"long s":             "Clo\u017fe",
		"dotless i":          "Dism\u0131ss",
		"o slash":            "N\u00f8",
		"o slash in stop":    "St\u00f8p",
		"o slash in close":   "Cl\u00f8se",
		"d stroke":           "\u0111eny",
		"l stroke":           "Ignore \u0142",
		"h stroke":           "\u0127old",
		"micro":              "\u00b5",
		"feminine ordinal":   "\u00aa",
		"masculine ordinal":  "\u00ba",
		"ligature oe":        "\u0153uvre",
		"ligature ae":        "\u00e6",
		"sharp s":            "Stra\u00dfe",
		"annule":             "Annule",
		"annulez":            "Annulez",
		"refusez":            "Refusez",
		"arrete":             "Arrête",
		"arretez":            "Arrêtez",
		"rejette":            "Rejette",
		"cancelled":          "Cancelled",
		"abandon":            "Abandon",
		"abandonner":         "Abandonner",
		"ignore":             "Ignore",
		"declined":           "Declined",
		"ferme":              "Ferme",
		"fermez":             "Fermez",
		"never":              "Never",
		"nope":               "Nope",
		"discard":            "Discard",
		"leave":              "Leave",
		"quit":               "Quit",
		"exit":               "Exit",
		"jamais":             "Jamais",
		"laisse":             "Laisse",
		"laisser":            "Laisser",
		"laissez":            "Laissez",
		"nein":               "Nein",
		"newline":            "Delete\nit",
	} {
		t.Run(name, func(t *testing.T) {
			_, err := card.ActionLabel("confirm_label", label)

			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.Contains(t, err.Error(), "confirm_label")
			if strings.TrimSpace(label) != "" {
				assert.NotContains(t, err.Error(), strings.TrimSpace(label))
			}
		})
	}
}
