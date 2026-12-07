package remember

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"time"

	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/tool"
)

// DefaultStatusTimeout bounds a run of remember status: remember gives its server 3 s to answer,
// and says it does not when it does not.
const DefaultStatusTimeout = 8 * time.Second

// StatusOf runs remember status --json for userID, which exits 0 whatever the state of the home.
func (c *cli) StatusOf(ctx context.Context, userID string) (Status, error) {
	ctx, cancel := context.WithTimeout(ctx, c.options.StatusTimeout)
	defer cancel()
	out, err := c.Run(ctx, userID, Command{Args: []string{"status", "--json"}})
	if err != nil {
		return Status{}, err
	}
	var status Status
	if err := json.Unmarshal(out, &status); err != nil {
		return Status{}, fmt.Errorf("%w: remember status printed no status: %w", errNoStatus, err)
	}
	return status, nil
}

// errNoStatus is returned when remember status exits 0 without printing a status, as a remember
// older than its --json does.
var errNoStatus = errors.New("REMEMBER_NO_STATUS")

// Status tells whether remember is installed, and what it is for the user ctx carries, or for the
// default user without one.
func (c *cli) Status(ctx context.Context) tool.Status {
	userID, err := identity.UserFrom(ctx)
	if err != nil {
		userID, err = c.defaultUserID(ctx)
	}
	path, found := c.Find(ctx)
	if !found {
		return tool.Status{
			Name: Name, Title: Title,
			Reason: "remember is neither in the PATH nor where go install puts it (go install github.com/hubloo/remember@latest)",
		}
	}
	if err != nil {
		return tool.Status{
			Name: Name, Title: Title, Installed: true, Path: path, Problem: tool.ProblemUnreachable,
			Reason: fmt.Sprintf("the user remember would run for is unknown: %v", err),
		}
	}
	status, err := c.StatusOf(ctx, userID)
	return toolStatus(path, status, err)
}

// toolStatus is the tool a status, or the failure to read one, tells of the remember at path.
func toolStatus(path string, status Status, err error) tool.Status {
	st := tool.Status{Name: Name, Title: Title, Installed: true, Path: path, Version: status.Version}
	switch {
	case errors.Is(err, errNoStatus) || outdated(err):
		st.Problem = tool.ProblemOutdated
		st.Reason = "remember prints no status hubloo reads (remember status --json): update it"
		return st
	case err != nil:
		st.Problem = tool.ProblemUnreachable
		st.Reason = fmt.Sprintf("remember status failed: %v", err)
		return st
	case !status.Joined():
		st.Problem = tool.ProblemNotJoined
		st.Reason = "this user has not joined a server of remember on this machine: join it from the settings of the app, " +
			"or with remember join from a shell for the user of the Mac"
		return st
	}
	if status.Server != "" {
		st.Account = &tool.Account{Server: status.Server, Name: status.Person}
	}
	switch status.Problem {
	case ProblemUnreachable:
		st.Problem = tool.ProblemUnreachable
		st.Reason = fmt.Sprintf("the server of remember at %s does not answer", status.Server)
	case ProblemIncompatible:
		st.Problem = tool.ProblemIncompatible
		st.Reason = fmt.Sprintf("the server of remember at %s serves no API remember %s speaks: update the older of the two",
			status.Server, status.Version)
	}
	return st
}

// outdated tells whether err is a run of a remember that knows no command or flag it was given.
func outdated(err error) bool {
	runErr, ok := errors.AsType[*RunError](err)
	return ok && runErr.Outdated
}
