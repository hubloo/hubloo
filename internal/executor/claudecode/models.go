package claudecode

import (
	"cmp"
	"regexp"
	"slices"
	"strconv"
	"strings"

	runnerv1 "github.com/hubloo/hubloo/internal/gen/hubloo/runner/v1"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// providers are the providers of the models, in the order of the menu.
var providers = []string{"anthropic", "bedrock", "vertex", "foundry"}

// switches are the variables of Claude Code that switch it from anthropic to another provider.
var switches = []struct{ variable, provider string }{
	{"CLAUDE_CODE_USE_BEDROCK", "bedrock"},
	{"CLAUDE_CODE_USE_VERTEX", "vertex"},
	{"CLAUDE_CODE_USE_FOUNDRY", "foundry"},
}

// families are the families of the models, from the most to the least capable.
var families = []string{"fable", "opus", "sonnet", "haiku"}

var (
	// versionAfter reads the version that follows the family, as in claude-opus-4-1-20250805; a
	// part longer than two digits is a date.
	versionAfter = regexp.MustCompile(`(fable|opus|sonnet|haiku)-(\d{1,2})(?:[-.](\d{1,2}))?(?:$|[^0-9])`)
	// versionBefore reads the version that precedes the family, as in claude-3-5-sonnet-20241022.
	versionBefore = regexp.MustCompile(`claude-(\d{1,2})(?:[-.](\d{1,2}))?-(?:fable|opus|sonnet|haiku)`)
	// versionShown reads the version in the name shown, as in Opus 4.1.
	versionShown = regexp.MustCompile(`(\d{1,2}(?:\.\d{1,2})?)`)
)

// providerOf returns the provider the environment of a session switches Claude Code to; empty
// when it switches to none, and the identifier of each model tells.
func providerOf(env map[string]string) string {
	for _, s := range switches {
		if value := strings.ToLower(env[s.variable]); value != "" && value != "0" && value != "false" {
			return s.provider
		}
	}
	return ""
}

// menuModels turns the models the agent gives into those of the menu, in its order: by provider,
// then by family from the most capable, then by version from the newest, an alias before the
// versions it covers; the agent's own order breaks the ties.
func menuModels(infos []*runnerv1.ModelInfo, provider string) []*hubloov1.Model {
	models := make([]*hubloov1.Model, 0, len(infos))
	for _, info := range infos {
		id := strings.ToLower(cmp.Or(info.GetResolvedModel(), info.GetValue()))
		family := familyOf(id, strings.ToLower(info.GetDisplayName()))
		models = append(models, &hubloov1.Model{
			Id:           info.GetValue(),
			ResolvedId:   info.GetResolvedModel(),
			DisplayName:  info.GetDisplayName(),
			Description:  info.GetDescription(),
			Provider:     cmp.Or(provider, providerOfModel(id)),
			Family:       family,
			Version:      versionOf(id, info.GetDisplayName(), family),
			EffortLevels: info.GetEffortLevels(),
		})
	}
	slices.SortStableFunc(models, func(a, b *hubloov1.Model) int {
		return cmp.Or(
			cmp.Compare(rank(providers, a.GetProvider()), rank(providers, b.GetProvider())),
			cmp.Compare(rank(families, a.GetFamily()), rank(families, b.GetFamily())),
			compareVersions(b.GetVersion(), a.GetVersion()),
		)
	})
	for i, model := range models {
		model.Order = int32(i) //nolint:gosec // a menu holds far fewer than 2^31 models
	}
	return models
}

// providerOfModel tells the provider from the identifier of a model: those of Bedrock name
// anthropic. or an ARN, those of Vertex carry their date after an @.
func providerOfModel(id string) string {
	switch {
	case strings.Contains(id, "anthropic.") || strings.HasPrefix(id, "arn:aws:bedrock"):
		return "bedrock"
	case strings.Contains(id, "@"):
		return "vertex"
	default:
		return "anthropic"
	}
}

func familyOf(id, shown string) string {
	for _, text := range []string{id, shown} {
		for _, family := range families {
			if strings.Contains(text, family) {
				return family
			}
		}
	}
	return ""
}

// versionOf reads the version of a model from its identifier, else from the name shown; empty for
// an alias such as opus, which stands for the newest.
func versionOf(id, shown, family string) string {
	if family == "" {
		return ""
	}
	if m := versionAfter.FindStringSubmatch(id); m != nil {
		return joinVersion(m[2], m[3])
	}
	if m := versionBefore.FindStringSubmatch(id); m != nil {
		return joinVersion(m[1], m[2])
	}
	return versionShown.FindString(shown)
}

func joinVersion(major, minor string) string {
	if minor == "" {
		return major
	}
	return major + "." + minor
}

// rank is the place of value in order, after every other when it is not there.
func rank(order []string, value string) int {
	if i := slices.Index(order, value); i >= 0 {
		return i
	}
	return len(order)
}

// compareVersions compares two versions part by part; an empty one, an alias for the newest, is
// greater than every other.
func compareVersions(a, b string) int {
	switch {
	case a == b:
		return 0
	case a == "":
		return 1
	case b == "":
		return -1
	}
	as, bs := strings.Split(a, "."), strings.Split(b, ".")
	for i := range max(len(as), len(bs)) {
		if c := cmp.Compare(part(as, i), part(bs, i)); c != 0 {
			return c
		}
	}
	return 0
}

func part(parts []string, i int) int {
	if i >= len(parts) {
		return 0
	}
	n, _ := strconv.Atoi(parts[i])
	return n
}
