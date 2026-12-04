package colony

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	"github.com/hubloo/colony/pkg/client"
	colonyv1 "github.com/hubloo/colony/pkg/gen/colony/v1"
)

// rootVariable names the root of Colony in the environment of the user; ~/.colony without it.
const rootVariable = "COLONY_ROOT"

// errNoEnvironments is what the client answers for the environments, which this version of the
// public client of Colony does not serve.
var errNoEnvironments = fmt.Errorf("%w: the client of colony serves no environments yet", ErrIncompatibleAPI)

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

func (c *colonyClient) AddRepository(context.Context, string) (string, error) {
	return "", errNoEnvironments
}

func (c *colonyClient) CreateEnvironment(context.Context, NewEnvironment) (Environment, error) {
	return Environment{}, errNoEnvironments
}

func (c *colonyClient) Environment(context.Context, string) (Environment, error) {
	return Environment{}, errNoEnvironments
}

func (c *colonyClient) RemoveEnvironment(context.Context, string, bool) error {
	return errNoEnvironments
}
