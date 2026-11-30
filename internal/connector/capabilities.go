package connector

import (
	"context"
	"slices"
	"strings"
	"time"
)

// PullRequests is the capability of a connector holding pull requests (or merge requests).
type PullRequests interface {
	// ForBranch returns the newest pull request whose head is branch in repo; nil when there is none
	// or when the repository cannot be found.
	ForBranch(ctx context.Context, cred Credential, repo RepoRef, branch string) (*PullRequest, error)
}

// Checks is the capability of a connector running checks on commits (CI).
type Checks interface {
	// ForCommit returns the checks of the commit sha in repo, sorted by SortChecks; empty when there
	// are none or when the repository cannot be found.
	ForCommit(ctx context.Context, cred Credential, repo RepoRef, sha string) (CheckSummary, error)
}

// PullRequestState is the state of a pull request.
type PullRequestState string

// The states of a pull request.
const (
	PullRequestOpen   PullRequestState = "open"
	PullRequestClosed PullRequestState = "closed"
	PullRequestMerged PullRequestState = "merged"
)

// PullRequest is a pull request, as the inspector shows it.
type PullRequest struct {
	Number int
	Title  string
	URL    string
	State  PullRequestState
	// Draft marks an open pull request not ready for review yet.
	Draft      bool
	HeadSHA    string
	BaseBranch string
}

// CheckStatus is the status of a check.
type CheckStatus string

// The statuses of a check.
const (
	CheckQueued    CheckStatus = "queued"
	CheckRunning   CheckStatus = "running"
	CheckSuccess   CheckStatus = "success"
	CheckFailure   CheckStatus = "failure"
	CheckCancelled CheckStatus = "cancelled"
	CheckSkipped   CheckStatus = "skipped"
)

// Check is one check of a commit.
type Check struct {
	Name   string
	Status CheckStatus
	// Duration is how long the check ran, once it finished; zero before, so that a running check
	// does not change at every refresh.
	Duration time.Duration
	URL      string
}

// CheckSummary is the checks of a commit and the name of the service running them.
type CheckSummary struct {
	// Provider is the name the inspector titles the checks with, such as "GitHub".
	Provider string
	// Checks are those the service listed, which may be fewer than Total.
	Checks []Check
	// Total is the number of checks of the commit, listed or not.
	Total int
	// Overall is the status of every check as the service sums them up, listed or not; empty when
	// the service does not say.
	Overall CheckStatus
}

// Truncated reports whether some checks were left out of Checks.
func (s CheckSummary) Truncated() bool { return s.Total > len(s.Checks) }

// Running reports whether a check is still queued or running.
func (s CheckSummary) Running() bool {
	if s.Overall != "" {
		return s.Overall == CheckQueued || s.Overall == CheckRunning
	}
	return slices.ContainsFunc(s.Checks, func(c Check) bool {
		return c.Status == CheckQueued || c.Status == CheckRunning
	})
}

// Status sums the checks up: Overall when the service says it, otherwise failure when one failed,
// running while one has not finished, success otherwise; empty when there is no check.
func (s CheckSummary) Status() CheckStatus {
	switch {
	case s.Overall != "":
		return s.Overall
	case len(s.Checks) == 0:
		return ""
	case slices.ContainsFunc(s.Checks, func(c Check) bool { return c.Status == CheckFailure }):
		return CheckFailure
	case s.Running():
		return CheckRunning
	default:
		return CheckSuccess
	}
}

// rank orders the statuses the way the inspector lists them: what needs attention first.
var rank = map[CheckStatus]int{
	CheckFailure:   0,
	CheckCancelled: 1,
	CheckRunning:   2,
	CheckQueued:    3,
	CheckSuccess:   4,
	CheckSkipped:   5,
}

// SortChecks sorts checks failures first, then those running, then successes, by name within a
// status.
func SortChecks(checks []Check) {
	slices.SortStableFunc(checks, func(a, b Check) int {
		if ra, rb := rank[a.Status], rank[b.Status]; ra != rb {
			return ra - rb
		}
		return strings.Compare(a.Name, b.Name)
	})
}
