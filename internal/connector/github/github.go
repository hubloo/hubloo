// Package github is the connector of GitHub: the pull request of a branch and the checks of a
// commit, read from the GraphQL API with the token of the OAuth App the user authorized in the app.
package github

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/rs/zerolog"
	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/connector"
	"github.com/hubloo/hubloo/pkg/version"
)

// Module provides the GitHub connector to the connector registry.
var Module = fx.Module("github", fx.Provide(
	fx.Annotate(New, fx.ResultTags(connector.Group)),
))

const (
	// ID identifies the connector.
	ID connector.ID = "github"
	// CredentialKey is the key of the credentials of the settings snapshot holding the token of the
	// user.
	CredentialKey = "github" //nolint:gosec // the name of a key, not a credential
	// Provider titles the checks in the inspector. The checks mix the jobs of Actions, the check runs
	// of other GitHub Apps and commit statuses, so the title names GitHub rather than Actions.
	Provider = "GitHub"
	// DefaultBaseURL is the API of github.com.
	DefaultBaseURL = "https://api.github.com"
)

// The defaults of Options.
const (
	// DefaultCacheTTL is shorter than the quickest pace of the poller: the cache only spares the
	// checks a pull request query has just read, never hides a change from the next refresh.
	DefaultCacheTTL = 5 * time.Second
	// DefaultMinRemaining keeps a reserve of the hourly rate limit for the other uses of the token.
	DefaultMinRemaining = 50
)

// errNotFound is a repository or a commit the token cannot see.
var errNotFound = errors.New("NOT_FOUND")

// Options tune the connector; the zero value of each field is its default.
type Options struct {
	// ClientID is the client identifier of the OAuth App, for the device flow of the app.
	ClientID string
	// BaseURL is the root of the API, such as that of a GitHub Enterprise Server.
	BaseURL string
	// HTTPClient sends the requests.
	HTTPClient *http.Client
	// Clock tells the time of the cache and of the rate limit.
	Clock connector.Clock
	// CacheTTL is how long the checks read with a pull request stay fresh.
	CacheTTL time.Duration
	// MinRemaining is the number of requests left under which the connector waits for the reset of
	// the rate limit.
	MinRemaining int
}

// github reads pull requests and checks from the GraphQL API.
//
// The REST API answers conditional requests (a 304 to an If-None-Match costs no rate limit), but it
// takes one request for the pull requests of a branch, one for the check runs and one for the
// statuses of the head commit. One GraphQL query reads all three for one point of the rate limit,
// less than the REST requests cost as soon as the checks change, which they keep doing while they
// run. GraphQL has no ETag, so the checks the query reads are kept a few seconds for ForCommit to
// answer from, and a refresh of the poller costs one request.
type github struct {
	opts Options
	log  zerolog.Logger

	mu      sync.Mutex
	limited map[string]time.Time
	cache   map[string]cached
}

type cached struct {
	summary connector.CheckSummary
	expires time.Time
}

// New returns the GitHub connector of the configuration.
func New(cfg config.Config, log zerolog.Logger) connector.Connector {
	return NewWithOptions(Options{ClientID: cfg.GitHubClientID}, log)
}

// NewWithOptions returns the GitHub connector tuned by opts.
func NewWithOptions(opts Options, log zerolog.Logger) connector.Connector {
	if opts.BaseURL == "" {
		opts.BaseURL = DefaultBaseURL
	}
	opts.BaseURL = strings.TrimSuffix(opts.BaseURL, "/")
	if opts.HTTPClient == nil {
		opts.HTTPClient = &http.Client{Timeout: 30 * time.Second}
	}
	if opts.Clock == nil {
		opts.Clock = connector.SystemClock()
	}
	if opts.CacheTTL == 0 {
		opts.CacheTTL = DefaultCacheTTL
	}
	if opts.MinRemaining == 0 {
		opts.MinRemaining = DefaultMinRemaining
	}
	return &github{
		opts:    opts,
		log:     log.With().Str("connector", string(ID)).Logger(),
		limited: map[string]time.Time{},
		cache:   map[string]cached{},
	}
}

func (g *github) ID() connector.ID { return ID }

func (g *github) Name() string { return "GitHub" }

func (g *github) Hosts() []string { return []string{"github.com"} }

// Auth is the device flow of the OAuth App, whose tokens do not expire. OAuth has no read-only scope
// for private repositories: repo is the narrowest that reads their pull requests, checks and
// statuses, those of the organizations of the user included, with no installation per
// organization. It grants writing too; the connector only reads.
func (g *github) Auth() connector.AuthMethod {
	return connector.DeviceFlow{ //nolint:gosec // public endpoints and a public client identifier
		ClientID:      g.opts.ClientID,
		DeviceCodeURL: "https://github.com/login/device/code",
		TokenURL:      "https://github.com/login/oauth/access_token",
		Scopes:        []string{"repo"},
		Permissions:   []string{"pull_requests:read", "checks:read", "statuses:read", "contents:read"},
		Key:           CredentialKey,
	}
}

func (g *github) Capabilities() []connector.Capability {
	return []connector.Capability{connector.CapabilityPullRequests, connector.CapabilityChecks}
}

func (g *github) ForBranch(ctx context.Context, cred connector.Credential, repo connector.RepoRef, branch string) (*connector.PullRequest, error) {
	var data pullRequestsData
	err := g.query(ctx, cred, pullRequestQuery, map[string]any{"owner": repo.Owner, "name": repo.Name, "branch": branch}, &data)
	if errors.Is(err, errNotFound) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if data.Repository == nil {
		return nil, nil
	}
	// An open pull request is the one the branch works on; otherwise the newest tells how it ended.
	for _, nodes := range []pullRequestNodes{data.Repository.Open, data.Repository.Newest} {
		for _, node := range nodes.Nodes {
			// headRefName matches the branches of forks too: only a branch of repo is the one watched.
			if node.IsCrossRepository {
				continue
			}
			if commits := node.Commits.Nodes; len(commits) == 1 && commits[0].Commit.OID == node.HeadRefOID {
				g.keep(cred, repo, node.HeadRefOID, summarize(commits[0].Commit.StatusCheckRollup))
			}
			return node.pullRequest(), nil
		}
	}
	return nil, nil
}

func (g *github) ForCommit(ctx context.Context, cred connector.Credential, repo connector.RepoRef, sha string) (connector.CheckSummary, error) {
	if summary, ok := g.kept(cred, repo, sha); ok {
		return summary, nil
	}
	var data commitData
	err := g.query(ctx, cred, commitQuery, map[string]any{"owner": repo.Owner, "name": repo.Name, "sha": sha}, &data)
	if errors.Is(err, errNotFound) {
		return summarize(nil), nil
	}
	if err != nil {
		return connector.CheckSummary{}, err
	}
	if data.Repository == nil || data.Repository.Object == nil {
		return summarize(nil), nil
	}
	summary := summarize(data.Repository.Object.StatusCheckRollup)
	g.keep(cred, repo, sha, summary)
	return summary, nil
}

// query sends a GraphQL query and decodes its data into out.
func (g *github) query(ctx context.Context, cred connector.Credential, query string, variables map[string]any, out any) error {
	if cred.IsZero() {
		return fmt.Errorf("%w: no github token", connector.ErrUnauthorized)
	}
	key := fingerprint(cred)
	if until, limited := g.limitedUntil(key); limited {
		return &connector.RateLimitError{Reset: until}
	}
	body, err := json.Marshal(map[string]any{"query": query, "variables": variables})
	if err != nil {
		return fmt.Errorf("encode the github query: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, g.opts.BaseURL+"/graphql", bytes.NewReader(body))
	if err != nil {
		return fmt.Errorf("build the github request: %w", err)
	}
	req.Header.Set("Authorization", "Bearer "+cred.Secret())
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", "hubloo/"+version.Version)
	resp, err := g.opts.HTTPClient.Do(req)
	if err != nil {
		return fmt.Errorf("reach github: %w", err)
	}
	defer func() { _ = resp.Body.Close() }()
	g.log.Debug().Int("status", resp.StatusCode).Str("remaining", resp.Header.Get("X-RateLimit-Remaining")).Msg("graphql")
	g.watchLimit(key, resp.Header)

	switch {
	case resp.StatusCode == http.StatusUnauthorized:
		return connector.ErrUnauthorized
	case resp.StatusCode == http.StatusNotFound:
		return errNotFound
	case resp.StatusCode == http.StatusTooManyRequests, resp.StatusCode == http.StatusForbidden:
		// GraphQL answers a missing permission with a 200 and a FORBIDDEN error: a 403 is a rate
		// limit, often a secondary one that says neither Retry-After nor a spent quota.
		return g.rateLimited(key, resp.Header)
	case resp.StatusCode < 200 || resp.StatusCode > 299:
		return fmt.Errorf("github answered %d", resp.StatusCode)
	}

	var envelope struct {
		Data   json.RawMessage `json:"data"`
		Errors []struct {
			Type    string `json:"type"`
			Message string `json:"message"`
		} `json:"errors"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 8<<20)).Decode(&envelope); err != nil {
		return fmt.Errorf("decode the github answer: %w", err)
	}
	for _, e := range envelope.Errors {
		switch e.Type {
		case "NOT_FOUND":
			return errNotFound
		case "RATE_LIMITED":
			return g.rateLimited(key, resp.Header)
		case "FORBIDDEN":
			return connector.ErrForbidden
		}
	}
	if len(envelope.Errors) > 0 {
		return fmt.Errorf("github refused the query: %s", envelope.Errors[0].Message)
	}
	if err := json.Unmarshal(envelope.Data, out); err != nil {
		return fmt.Errorf("decode the github data: %w", err)
	}
	return nil
}

// watchLimit waits for the reset once fewer than MinRemaining requests are left.
func (g *github) watchLimit(key string, h http.Header) {
	remaining, err := strconv.Atoi(h.Get("X-RateLimit-Remaining"))
	if err != nil || remaining >= g.opts.MinRemaining {
		return
	}
	if reset, ok := resetOf(h); ok {
		g.limit(key, reset)
	}
}

// rateLimited records a refusal of the rate limit: until Retry-After when GitHub says it, the reset
// of the window once its quota is spent, a minute otherwise. The reset alone does not count: it is
// sent with every answer, and a secondary limit lifts long before it.
func (g *github) rateLimited(key string, h http.Header) error {
	until := g.opts.Clock.Now().Add(time.Minute)
	if seconds, err := strconv.Atoi(h.Get("Retry-After")); err == nil {
		until = g.opts.Clock.Now().Add(time.Duration(seconds) * time.Second)
	} else if reset, ok := resetOf(h); ok && h.Get("X-RateLimit-Remaining") == "0" {
		until = reset
	}
	g.limit(key, until)
	return &connector.RateLimitError{Reset: until}
}

func resetOf(h http.Header) (time.Time, bool) {
	seconds, err := strconv.ParseInt(h.Get("X-RateLimit-Reset"), 10, 64)
	if err != nil {
		return time.Time{}, false
	}
	return time.Unix(seconds, 0), true
}

func (g *github) limit(key string, until time.Time) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.limited[key] = until
}

func (g *github) limitedUntil(key string) (time.Time, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	until, ok := g.limited[key]
	if !ok {
		return time.Time{}, false
	}
	if !g.opts.Clock.Now().Before(until) {
		delete(g.limited, key)
		return time.Time{}, false
	}
	return until, true
}

func (g *github) keep(cred connector.Credential, repo connector.RepoRef, sha string, summary connector.CheckSummary) {
	g.mu.Lock()
	defer g.mu.Unlock()
	now := g.opts.Clock.Now()
	for key, entry := range g.cache {
		if !now.Before(entry.expires) {
			delete(g.cache, key)
		}
	}
	g.cache[cacheKey(cred, repo, sha)] = cached{summary: summary, expires: now.Add(g.opts.CacheTTL)}
}

func (g *github) kept(cred connector.Credential, repo connector.RepoRef, sha string) (connector.CheckSummary, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	entry, ok := g.cache[cacheKey(cred, repo, sha)]
	if !ok || !g.opts.Clock.Now().Before(entry.expires) {
		return connector.CheckSummary{}, false
	}
	return entry.summary, true
}

// cacheKey keeps the answers of one token apart from those of another, which may see less.
func cacheKey(cred connector.Credential, repo connector.RepoRef, sha string) string {
	return fingerprint(cred) + " " + strings.ToLower(repo.String()) + " " + sha
}

// fingerprint names a token without keeping it.
func fingerprint(cred connector.Credential) string {
	sum := sha256.Sum256([]byte(cred.Secret()))
	return hex.EncodeToString(sum[:8])
}
