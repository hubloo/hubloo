package remember

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/tool"
)

// DefaultJoinTimeout bounds a run of remember join, which gives itself 30 s for a handshake and one
// request across the network.
const DefaultJoinTimeout = 45 * time.Second

// joinExitRefused is the code remember join exits with when it refuses the code, or its server
// does.
const joinExitRefused = 2

// refusals are the codes of a join refused, which a new code may mend, as the API tells them:
// remember refuses the name of the machine with its INVALID_ARGUMENT.
var refusals = []struct{ remember, api string }{
	{"INVALID_PAIRING_CODE", "INVALID_PAIRING_CODE"},
	{"PAIRING_REFUSED", "PAIRING_REFUSED"},
	{"RATE_LIMITED", "RATE_LIMITED"},
	{"UNSUPPORTED_MODE", "UNSUPPORTED_MODE"},
	{"INVALID_ARGUMENT", "JOIN_NAME_REFUSED"},
}

// Join runs remember join for userID into its home, named after the machine as its owner sees it,
// the code on its input, and returns the tool as userID sees it once joined. The joins of one user
// run one at a time: two in one home would race for its pairing.
func (c *cli) Join(ctx context.Context, userID, code string) (tool.Status, error) {
	unlock, err := c.lockJoin(ctx, userID)
	if err != nil {
		return tool.Status{}, fmt.Errorf("wait for the join of the user under way: %w", err)
	}
	defer unlock()
	args := []string{"join"}
	if name := c.machineName(ctx); name != "" {
		args = append(args, "--name", name)
	}
	joinCtx, cancel := context.WithTimeout(ctx, c.options.JoinTimeout)
	_, err = c.Run(joinCtx, userID, Command{Args: args, Stdin: []byte(strings.TrimSpace(code) + "\n")})
	cancel()
	if err != nil {
		return tool.Status{}, joinError(err)
	}
	path, _ := c.Find(ctx)
	home, err := c.Home(ctx, userID)
	if err != nil {
		return tool.Status{}, err
	}
	status, err := c.StatusOf(ctx, path, userID)
	return toolStatus(path, home, status, err), nil
}

// lockJoin holds the join of userID, waiting for the one under way while ctx lets it, and returns
// what lets it go.
func (c *cli) lockJoin(ctx context.Context, userID string) (func(), error) {
	c.mu.Lock()
	held, ok := c.joins[userID]
	if !ok {
		held = make(chan struct{}, 1)
		c.joins[userID] = held
	}
	c.mu.Unlock()
	select {
	case held <- struct{}{}:
		return func() { <-held }, nil
	case <-ctx.Done():
		return nil, ctx.Err() //nolint:wrapcheck // the caller says what it waited for
	}
}

// machineName is the name of the machine, as its owner sees it; empty when unknown, for remember to
// take its host name.
func (c *cli) machineName(ctx context.Context) string {
	if c.machines == nil {
		return ""
	}
	machine, err := c.machines.Get(ctx)
	if err != nil {
		c.log.Warn().Err(err).Msg("read the name of the machine for remember")
		return ""
	}
	return machine.GetName()
}

// joinError is the error of the tools a failed join stands for: the code remember printed, never
// its sentence, which may quote the code.
func joinError(err error) error {
	if errors.Is(err, ErrNotFound) {
		return fmt.Errorf("join remember: %w", tool.ErrNotInstalled)
	}
	runErr, ok := errors.AsType[*RunError](err)
	if !ok {
		return fmt.Errorf("join remember: %w", err)
	}
	switch {
	case runErr.Outdated:
		// A remember older than the flags the service gives remember join.
		return fmt.Errorf("join remember: %w", tool.ErrOutdated)
	case runErr.Has("UNREACHABLE") || runErr.Has("UNAVAILABLE"):
		return fmt.Errorf("join remember: %w", tool.ErrUnreachable)
	case runErr.Has("INCOMPATIBLE_API"):
		return fmt.Errorf("join remember: %w", tool.ErrIncompatible)
	case runErr.machineCode() != "":
		return &tool.MachineError{Code: runErr.machineCode()}
	}
	for _, refusal := range refusals {
		if runErr.Has(refusal.remember) {
			return &tool.RefusedError{Code: refusal.api}
		}
	}
	if runErr.ExitCode == joinExitRefused {
		return &tool.RefusedError{Code: "JOIN_REFUSED"}
	}
	return fmt.Errorf("join remember: %w", runErr)
}
