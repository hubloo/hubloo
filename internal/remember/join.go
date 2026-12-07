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

// refusals are the codes of a join refused, which a new code or another name may fix.
var refusals = []string{
	"INVALID_PAIRING_CODE", "PAIRING_REFUSED", "RATE_LIMITED", "INVALID_ARGUMENT", "UNSUPPORTED_MODE",
}

// Join runs remember join for userID into its home, named after the machine as its owner sees it,
// the code on its input, and returns the tool as userID sees it once joined.
func (c *cli) Join(ctx context.Context, userID, code string) (tool.Status, error) {
	args := []string{"join"}
	if name := c.machineName(ctx); name != "" {
		args = append(args, "--name", name)
	}
	joinCtx, cancel := context.WithTimeout(ctx, c.options.JoinTimeout)
	_, err := c.Run(joinCtx, userID, Command{Args: args, Stdin: []byte(strings.TrimSpace(code) + "\n")})
	cancel()
	if err != nil {
		return tool.Status{}, joinError(err)
	}
	path, _ := c.Find(ctx)
	status, err := c.StatusOf(ctx, userID)
	return toolStatus(path, status, err), nil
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
	if runErr.Has("UNREACHABLE") || runErr.Has("UNAVAILABLE") {
		return fmt.Errorf("join remember: %w", tool.ErrUnreachable)
	}
	for _, code := range refusals {
		if runErr.Has(code) {
			return &tool.RefusedError{Code: code}
		}
	}
	if runErr.ExitCode == joinExitRefused {
		return &tool.RefusedError{Code: "JOIN_REFUSED"}
	}
	return fmt.Errorf("join remember: remember join exited with code %d", runErr.ExitCode)
}
