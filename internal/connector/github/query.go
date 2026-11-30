package github

import (
	"time"

	"github.com/hubloo/hubloo/internal/connector"
)

// rollupFragment reads the checks of a commit: the check runs of the GitHub Apps (Actions among
// them) and the commit statuses of the older integrations.
const rollupFragment = `
fragment Rollup on Commit {
  statusCheckRollup {
    state
    contexts(first: 100) {
      totalCount
      nodes {
        __typename
        ... on CheckRun { name status conclusion startedAt completedAt detailsUrl }
        ... on StatusContext { context state targetUrl }
      }
    }
  }
}`

// pullRequestQuery reads the open pull requests of a head branch and its newest ones, with the
// checks of their head commit, in one request. Forks may have a branch of the same name: the open
// ones are read apart so that the pull requests of forks cannot push an open one of the repository
// out of the newest.
const pullRequestQuery = `
query PullRequestForBranch($owner: String!, $name: String!, $branch: String!) {
  repository(owner: $owner, name: $name) {
    open: pullRequests(headRefName: $branch, states: [OPEN], first: 5, orderBy: {field: CREATED_AT, direction: DESC}) {
      nodes { ...PullRequest }
    }
    newest: pullRequests(headRefName: $branch, first: 5, orderBy: {field: CREATED_AT, direction: DESC}) {
      nodes { ...PullRequest }
    }
  }
}

fragment PullRequest on PullRequest {
  number
  title
  url
  state
  isDraft
  baseRefName
  headRefOid
  isCrossRepository
  commits(last: 1) { nodes { commit { oid ...Rollup } } }
}` + rollupFragment

// commitQuery reads the checks of a commit.
const commitQuery = `
query ChecksForCommit($owner: String!, $name: String!, $sha: GitObjectID!) {
  repository(owner: $owner, name: $name) {
    object(oid: $sha) { ... on Commit { oid ...Rollup } }
  }
}` + rollupFragment

type pullRequestsData struct {
	Repository *struct {
		Open   pullRequestNodes `json:"open"`
		Newest pullRequestNodes `json:"newest"`
	} `json:"repository"`
}

type pullRequestNodes struct {
	Nodes []pullRequestNode `json:"nodes"`
}

type pullRequestNode struct {
	Number      int    `json:"number"`
	Title       string `json:"title"`
	URL         string `json:"url"`
	State       string `json:"state"`
	IsDraft     bool   `json:"isDraft"`
	BaseRefName string `json:"baseRefName"`
	HeadRefOID  string `json:"headRefOid"`
	// IsCrossRepository marks a pull request from a fork, whatever became of the fork since.
	IsCrossRepository bool `json:"isCrossRepository"`
	Commits           struct {
		Nodes []struct {
			Commit commitNode `json:"commit"`
		} `json:"nodes"`
	} `json:"commits"`
}

type commitData struct {
	Repository *struct {
		Object *commitNode `json:"object"`
	} `json:"repository"`
}

type commitNode struct {
	OID               string  `json:"oid"`
	StatusCheckRollup *rollup `json:"statusCheckRollup"`
}

// rollup lists at most 100 checks; its state and its count cover them all.
type rollup struct {
	State    string `json:"state"`
	Contexts struct {
		TotalCount int           `json:"totalCount"`
		Nodes      []contextNode `json:"nodes"`
	} `json:"contexts"`
}

// contextNode is a CheckRun or a StatusContext, told apart by Typename.
type contextNode struct {
	Typename    string     `json:"__typename"`
	Name        string     `json:"name"`
	Status      string     `json:"status"`
	Conclusion  string     `json:"conclusion"`
	StartedAt   *time.Time `json:"startedAt"`
	CompletedAt *time.Time `json:"completedAt"`
	DetailsURL  string     `json:"detailsUrl"`
	Context     string     `json:"context"`
	State       string     `json:"state"`
	TargetURL   string     `json:"targetUrl"`
}

func (n pullRequestNode) pullRequest() *connector.PullRequest {
	state := connector.PullRequestOpen
	switch n.State {
	case "MERGED":
		state = connector.PullRequestMerged
	case "CLOSED":
		state = connector.PullRequestClosed
	}
	return &connector.PullRequest{
		Number:     n.Number,
		Title:      n.Title,
		URL:        n.URL,
		State:      state,
		Draft:      state == connector.PullRequestOpen && n.IsDraft,
		HeadSHA:    n.HeadRefOID,
		BaseBranch: n.BaseRefName,
	}
}

// summarize turns the rollup of a commit into its checks, sorted for the inspector.
func summarize(r *rollup) connector.CheckSummary {
	summary := connector.CheckSummary{Provider: Provider}
	if r == nil {
		return summary
	}
	for _, node := range r.Contexts.Nodes {
		switch node.Typename {
		case "CheckRun":
			summary.Checks = append(summary.Checks, node.checkRun())
		case "StatusContext":
			summary.Checks = append(summary.Checks, node.statusContext())
		}
	}
	connector.SortChecks(summary.Checks)
	summary.Total = max(r.Contexts.TotalCount, len(summary.Checks))
	summary.Overall = rollupStatus(r.State)
	return summary
}

func rollupStatus(state string) connector.CheckStatus {
	switch state {
	case "SUCCESS":
		return connector.CheckSuccess
	case "PENDING":
		return connector.CheckRunning
	case "EXPECTED":
		return connector.CheckQueued
	case "ERROR", "FAILURE":
		return connector.CheckFailure
	default:
		return ""
	}
}

func (n contextNode) checkRun() connector.Check {
	check := connector.Check{Name: n.Name, URL: n.DetailsURL}
	switch n.Status {
	case "COMPLETED":
		check.Status = conclusionStatus(n.Conclusion)
		if n.StartedAt != nil && n.CompletedAt != nil && n.CompletedAt.After(*n.StartedAt) {
			check.Duration = n.CompletedAt.Sub(*n.StartedAt)
		}
	case "IN_PROGRESS":
		check.Status = connector.CheckRunning
	default:
		// QUEUED, WAITING, PENDING, REQUESTED: not started yet.
		check.Status = connector.CheckQueued
	}
	return check
}

func conclusionStatus(conclusion string) connector.CheckStatus {
	switch conclusion {
	case "SUCCESS", "NEUTRAL":
		return connector.CheckSuccess
	case "CANCELLED":
		return connector.CheckCancelled
	case "SKIPPED", "STALE":
		return connector.CheckSkipped
	default:
		// FAILURE, TIMED_OUT, STARTUP_FAILURE, ACTION_REQUIRED: the user has something to do.
		return connector.CheckFailure
	}
}

// statusContext reads a commit status, which says pending without telling queued from running.
func (n contextNode) statusContext() connector.Check {
	check := connector.Check{Name: n.Context, URL: n.TargetURL}
	switch n.State {
	case "SUCCESS":
		check.Status = connector.CheckSuccess
	case "PENDING":
		check.Status = connector.CheckRunning
	case "EXPECTED":
		check.Status = connector.CheckQueued
	default:
		// ERROR, FAILURE.
		check.Status = connector.CheckFailure
	}
	return check
}
