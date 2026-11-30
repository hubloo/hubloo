package builtin

import (
	"context"
	"fmt"
	"strconv"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

// The symbols of the git rows. The worktree, a folder holding a branch, has no SF Symbol: it is a
// symbol of the design system.
const (
	symbolBranch      = "arrow.triangle.branch"
	symbolFolder      = "folder"
	symbolWorktree    = "folder.branch"
	symbolPullRequest = "arrow.triangle.pull"
	symbolMerged      = "arrow.triangle.merge"
)

type gitBlock struct{}

// NewGit returns the block of the repository: the branch and its commits to push, the folder of
// work and its uncommitted lines, the pull request. Each row disappears when it has nothing.
func NewGit() module.Block {
	return gitBlock{}
}

func (gitBlock) ID() string   { return "git" }
func (gitBlock) Order() int32 { return orderGit }
func (gitBlock) Requires() []module.Capability {
	return []module.Capability{module.CapabilityGit}
}

func (gitBlock) Compute(ctx context.Context, in module.Input) (*hubloov1.View, error) {
	if in.Git == nil {
		return nil, nil
	}
	state, err := in.Git.Git(ctx, in.SessionID)
	if err != nil {
		return nil, fmt.Errorf("read the repository: %w", err)
	}
	var rows []*hubloov1.View
	if state.Branch != "" {
		row := &hubloov1.Row{Symbol: symbolBranch, Text: state.Branch, Mono: true}
		if state.Ahead > 0 {
			row.TrailingValue = "↑" + strconv.Itoa(state.Ahead)
		}
		rows = append(rows, view.Row(row))
	}
	if row := folderRow(state); row != nil {
		rows = append(rows, view.Row(row))
	}
	if in.PullRequests != nil && in.Has(module.CapabilityPullRequests) {
		pr, err := in.PullRequests.PullRequest(ctx, in.SessionID)
		if err != nil {
			return nil, fmt.Errorf("read the pull request: %w", err)
		}
		if pr != nil {
			rows = append(rows, view.Row(pullRequestRow(pr)))
		}
	}
	if len(rows) == 0 {
		return nil, nil
	}
	return view.Section("Git", "", rows...), nil
}

// folderRow is the folder the session works in: its worktree, else the folder of the project.
func folderRow(state module.GitState) *hubloov1.Row {
	row := &hubloov1.Row{Symbol: symbolWorktree, Text: state.Worktree, Mono: true}
	if state.Worktree == "" {
		row.Symbol, row.Text = symbolFolder, state.ProjectFolder
	}
	if row.GetText() == "" {
		return nil
	}
	if state.Added > 0 || state.Removed > 0 {
		row.TrailingDiff = &hubloov1.DiffStats{
			Added:   int32(state.Added),   //nolint:gosec // a count of lines
			Removed: int32(state.Removed), //nolint:gosec // a count of lines
		}
	}
	return row
}

func pullRequestRow(pr *module.PullRequest) *hubloov1.Row {
	row := &hubloov1.Row{Symbol: symbolPullRequest, Text: pr.Title, Link: pr.URL}
	switch pr.State {
	case module.PullRequestUnknown:
		// The symbol keeps the neutral color rather than claim a state.
	case module.PullRequestOpen:
		row.SymbolTone = hubloov1.Tone_TONE_SUCCESS
	case module.PullRequestDraft:
		row.SymbolTone = hubloov1.Tone_TONE_SECONDARY
	case module.PullRequestMerged:
		row.Symbol, row.SymbolTone = symbolMerged, hubloov1.Tone_TONE_MERGED
	case module.PullRequestClosed:
		row.SymbolTone = hubloov1.Tone_TONE_DANGER
	}
	if pr.Number > 0 {
		row.TrailingValue = "#" + strconv.Itoa(pr.Number)
	}
	return row
}
