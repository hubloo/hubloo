package builtin

import (
	"context"
	"fmt"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

const (
	// commitsVisible is how many commits show before the list folds.
	commitsVisible = 3
	// shortHash is the length of the hash the rows show, as git abbreviates it.
	shortHash = 7
)

type commitsBlock struct{}

// NewCommits returns the block of the commits of the branch: the last three, then the others
// folded.
func NewCommits() module.Block {
	return commitsBlock{}
}

func (commitsBlock) ID() string   { return "commits" }
func (commitsBlock) Order() int32 { return orderCommits }
func (commitsBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityGit}
}

func (commitsBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.Git == nil {
		return nil, nil
	}
	state, err := in.Git.Git(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the repository: %w", err)
	}
	if len(state.Commits) == 0 {
		return nil, nil
	}
	rows := make([]*hubloov1.View, 0, len(state.Commits))
	for _, c := range state.Commits {
		row := &hubloov1.Row{Code: c.Hash[:min(len(c.Hash), shortHash)], Text: c.Subject}
		if !c.Time.IsZero() {
			row.TrailingValue = age(in.Now, c.Time)
		}
		rows = append(rows, view.Row(row))
	}
	// The fold counts every commit of the branch, not only those the state holds; past the
	// commits counted, it gives a lower bound.
	hidden := max(state.CommitCount, len(rows)) - commitsVisible
	more := fmt.Sprintf("%d de plus", hidden)
	if state.CommitCountTruncated {
		more = fmt.Sprintf("plus de %d", hidden)
	}
	return view.Section("Commits", "", view.Fold(commitsVisible, more, rows)...), nil
}
