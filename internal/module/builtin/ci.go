package builtin

import (
	"context"
	"fmt"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

// ciVisible is how many rows of checks show before the list folds.
const ciVisible = 5

type ciBlock struct{}

// NewCI returns the block of the checks, titled with their provider: the failures first, then
// those running, then every success in one row.
func NewCI() module.Block {
	return ciBlock{}
}

func (ciBlock) ID() string   { return "ci" }
func (ciBlock) Order() int32 { return orderCI }
func (ciBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityChecks}
}

// checkRanks orders the checks that show one row each, what needs the user first; the successes
// and the skipped checks have no row of their own.
var checkRanks = []struct {
	status module.CheckStatus
	kind   hubloov1.StatusKind
}{
	{module.CheckFailed, hubloov1.StatusKind_STATUS_KIND_FAILED},
	{module.CheckCancelled, hubloov1.StatusKind_STATUS_KIND_CANCELLED},
	{module.CheckRunning, hubloov1.StatusKind_STATUS_KIND_RUNNING},
	{module.CheckPending, hubloov1.StatusKind_STATUS_KIND_PENDING},
}

func (ciBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.Checks == nil {
		return nil, nil
	}
	checks, err := in.Checks.Checks(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the checks: %w", err)
	}
	var rows []*hubloov1.View
	for _, rank := range checkRanks {
		for _, c := range checks.Items {
			if c.Status != rank.status {
				continue
			}
			row := &hubloov1.Row{Status: rank.kind, Text: c.Name, Link: c.URL}
			if c.Duration > 0 {
				row.TrailingValue = duration(c.Duration)
			}
			rows = append(rows, view.Row(row))
		}
	}
	if succeeded := countChecks(checks.Items, module.CheckSucceeded); succeeded > 0 {
		rows = append(rows, view.Row(&hubloov1.Row{
			Status: hubloov1.StatusKind_STATUS_KIND_SUCCEEDED,
			Text:   successLabel(succeeded),
		}))
	}
	if len(rows) == 0 {
		return nil, nil
	}
	title := checks.Provider
	if title == "" {
		title = "CI"
	}
	return view.Section(title, "", view.Fold(ciVisible, moreLabel, rows)...), nil
}

func countChecks(checks []module.Check, status module.CheckStatus) int {
	n := 0
	for _, c := range checks {
		if c.Status == status {
			n++
		}
	}
	return n
}

func successLabel(n int) string {
	if n == 1 {
		return "1 vérification réussie"
	}
	return fmt.Sprintf("%d vérifications réussies", n)
}
