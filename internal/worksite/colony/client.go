package colony

import (
	"context"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/colony/pkg/client"
	colonyv1 "github.com/hubloo/colony/pkg/gen/colony/v1"

	"github.com/hubloo/hubloo/internal/workspace"
)

// rootVariable names the root of Colony in the environment of the user; ~/.colony without it.
const rootVariable = "COLONY_ROOT"

// colonyClient is the Service of the public client of Colony.
type colonyClient struct {
	client *client.Client
}

// ConnectClient is the Connect of the service and of hubloo doctor: the public client of Colony,
// on the root the COLONY_ROOT of environ names, else ~/.colony, which starts the service of Colony
// with program and environ when nothing answers.
func ConnectClient(program string, environ []string) (Service, error) {
	c, err := client.New(client.Options{Root: root(environ), Program: program, Environ: environ})
	if err != nil {
		return nil, fmt.Errorf("%w: %w", ErrUnreachable, err)
	}
	return &colonyClient{client: c}, nil
}

// root returns the root of Colony environ names; empty for the default root.
func root(environ []string) string {
	found := ""
	for _, entry := range environ {
		if value, ok := strings.CutPrefix(entry, rootVariable+"="); ok {
			found = value
		}
	}
	return found
}

func (c *colonyClient) Version(ctx context.Context) (Version, error) {
	got, err := c.client.Version(ctx)
	version := Version{Version: got.GetVersion(), APIs: got.GetApiVersions()}
	if err != nil {
		return version, serviceError(err)
	}
	// A service older than its environments answers their route as an unknown one.
	_, err = c.client.Environments(ctx)
	if apiErr, ok := errors.AsType[*client.APIError](err); ok && apiErr.Status == http.StatusNotFound {
		return version, nil
	}
	if err != nil {
		return version, serviceError(err)
	}
	version.Environments = true
	return version, nil
}

func (c *colonyClient) Close() {
	c.client.Close()
}

// serviceError maps an error of the client of Colony to the errors of a Service.
func serviceError(err error) error {
	switch {
	case errors.Is(err, client.ErrIncompatibleAPI):
		return fmt.Errorf("%w: %w", ErrIncompatibleAPI, err)
	case errors.Is(err, client.ErrDropped):
		return fmt.Errorf("%w: %w", ErrDropped, err)
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
		return err
	}
	return fmt.Errorf("%w: %w", ErrUnreachable, err)
}

func (c *colonyClient) Events(ctx context.Context) (EventStream, error) {
	events, err := c.client.Events(ctx)
	if err != nil {
		return nil, serviceError(err)
	}
	return &colonyEvents{events: events}, nil
}

// colonyEvents is the EventStream of the public client of Colony.
type colonyEvents struct {
	events *client.Events
}

func (e *colonyEvents) Started() time.Time {
	return timeOf(e.events.Hello.GetStarted())
}

func (e *colonyEvents) Next() (Event, error) {
	for {
		got, err := e.events.Next()
		if err != nil {
			return Event{}, serviceError(err)
		}
		if event, ok := eventOf(got); ok {
			return event, nil
		}
	}
}

func (e *colonyEvents) Close() error {
	if err := e.events.Close(); err != nil {
		return fmt.Errorf("close the events of colony: %w", err)
	}
	return nil
}

// eventOf is an event of Colony in the vocabulary of Hubloo; false for one the activity does not
// read, such as an environment created.
func eventOf(got *colonyv1.Event) (Event, bool) {
	event := Event{Time: timeOf(got.GetTime())}
	switch {
	case got.GetRunStarted() != nil:
		event.Kind, event.Run = EventRunStarted, runOf(got.GetRunStarted().GetRun())
	case got.GetRunEnded() != nil:
		event.Kind, event.Run = EventRunEnded, runOf(got.GetRunEnded().GetRun())
	case got.GetQueueSnapshot() != nil:
		event.Kind = EventQueue
		event.Running = runsOf(got.GetQueueSnapshot().GetRunning())
		event.Waiting = runsOf(got.GetQueueSnapshot().GetWaiting())
	default:
		return Event{}, false
	}
	return event, true
}

// timeOf is the time of a timestamp of Colony; zero when it has none.
func timeOf(ts *timestamppb.Timestamp) time.Time {
	if ts == nil {
		return time.Time{}
	}
	return ts.AsTime()
}

func runOf(run *colonyv1.Run) Run {
	return Run{ID: run.GetId(), Environment: run.GetEnvironment(), Command: run.GetCommand()}
}

func runsOf(runs []*colonyv1.Run) []Run {
	out := make([]Run, 0, len(runs))
	for _, run := range runs {
		out = append(out, runOf(run))
	}
	return out
}

func (c *colonyClient) AddRepository(ctx context.Context, url string) (string, error) {
	repository := repositoryOf(url)
	if repository == "" {
		return "", fmt.Errorf("the origin names no repository on a hosting server: %w", ErrNoRepository)
	}
	err := c.client.AddRepository(ctx, &colonyv1.AddRepositoryRequest{Repository: repository, Url: url})
	if err != nil && answerCode(err) != "REPOSITORY_EXISTS" {
		return "", apiError(err)
	}
	return repository, nil
}

// repositoryOf returns the repository an origin names, as owner/name, without its host; empty for an
// origin on no hosting server.
func repositoryOf(url string) string {
	normalized := workspace.NormalizeRemoteURL(url)
	_, repository, _ := strings.Cut(normalized, "/")
	return repository
}

func (c *colonyClient) CreateEnvironment(ctx context.Context, env NewEnvironment) (Environment, error) {
	got, err := c.client.CreateEnvironment(ctx, &colonyv1.CreateEnvironmentRequest{
		Repository: env.Repository, Name: env.Name, Branch: env.Branch, Base: env.Base, From: env.From,
	})
	if err != nil {
		return Environment{}, apiError(err)
	}
	return environmentOf(got), nil
}

func (c *colonyClient) Environment(ctx context.Context, name string) (Environment, error) {
	got, err := c.client.Environment(ctx, name)
	if err != nil {
		return Environment{}, apiError(err)
	}
	return environmentOf(got), nil
}

func (c *colonyClient) RemoveEnvironment(ctx context.Context, name string, discard bool) error {
	if err := c.client.RemoveEnvironment(ctx, &colonyv1.RemoveEnvironmentRequest{Name: name, Discard: discard}); err != nil {
		return apiError(err)
	}
	return nil
}

// environmentOf is an environment as the service tells it: its own worktree, the first.
func environmentOf(env *colonyv1.Environment) Environment {
	own := Environment{Name: env.GetName(), Repository: env.GetRepository()}
	if checkouts := env.GetCheckouts(); len(checkouts) > 0 {
		own.Branch, own.Path = checkouts[0].GetBranch(), checkouts[0].GetPath()
	}
	return own
}

// codes maps the stable codes of the service of Colony to the errors of a Service.
var codes = map[string]error{
	"ENV_NOT_FOUND":    ErrEnvironmentNotFound,
	"INVALID_SOURCE":   ErrEnvironmentNotFound,
	"INVALID_BRANCH":   ErrBranchNotFound,
	"INVALID_BASE":     ErrBranchNotFound,
	"NO_COLONY_FILE":   ErrNoColonyFile,
	"UNPUSHED_WORK":    ErrUnpushedWork,
	"UNCOMMITTED_WORK": ErrUncommittedWork,
}

// answerCode returns the stable code of an answer of the service that is not a success; empty for any
// other error.
func answerCode(err error) string {
	if apiErr, ok := errors.AsType[*client.APIError](err); ok {
		return apiErr.Code
	}
	return ""
}

// apiError maps an error of a request about the environments to the errors of a Service, keeping
// the stable code of the service and leaving out its sentence, which may name an origin.
func apiError(err error) error {
	code := answerCode(err)
	if code == "" {
		return serviceError(err)
	}
	if known, ok := codes[code]; ok {
		return known
	}
	return fmt.Errorf("%w: %s", ErrRefused, code)
}
