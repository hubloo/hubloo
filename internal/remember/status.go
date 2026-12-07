package remember

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"time"

	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/tool"
)

// DefaultStatusTimeout bounds a run of remember status: remember gives its server 3 s to answer,
// and says it does not when it does not.
const DefaultStatusTimeout = 8 * time.Second

// DefaultLocalStatusTimeout bounds a run of remember status --local, which reads the home alone and
// never calls the server.
const DefaultLocalStatusTimeout = 5 * time.Second

// localFlag makes remember status read the home alone, never asking the server.
const localFlag = "--local"

// StatusOf runs remember status --json for userID, which exits 0 whatever the state of the home.
func (c *cli) StatusOf(ctx context.Context, path, userID string) (Status, error) {
	ctx, cancel := context.WithTimeout(ctx, c.options.StatusTimeout)
	defer cancel()
	out, err := c.runAt(ctx, path, userID, Command{Args: []string{"status", "--json"}})
	if err != nil {
		return Status{}, err
	}
	return parseStatus(out)
}

// LocalStatusOf runs remember status --json --local for userID, within the LocalStatusTimeout of
// the options.
func (c *cli) LocalStatusOf(ctx context.Context, path, userID string) (Status, error) {
	ctx, cancel := context.WithTimeout(ctx, c.options.LocalStatusTimeout)
	defer cancel()
	out, err := c.runAt(ctx, path, userID, Command{Args: []string{"status", "--json", localFlag}})
	if runErr, ok := errors.AsType[*RunError](err); ok && slices.Contains(runErr.UnknownFlags, localFlag) {
		return Status{}, fmt.Errorf("%w: %w", ErrNoLocalStatus, err)
	}
	if err != nil {
		return Status{}, err
	}
	return parseStatus(out)
}

// parseStatus reads what remember status --json printed.
func parseStatus(out []byte) (Status, error) {
	var status Status
	if err := json.Unmarshal(out, &status); err != nil {
		return Status{}, fmt.Errorf("%w: remember status printed no status: %w", errNoStatus, err)
	}
	return status, nil
}

// errNoStatus is returned when remember status exits 0 without printing a status, as a remember
// older than its --json does.
var errNoStatus = errors.New("REMEMBER_NO_STATUS")

// ErrNoLocalStatus is returned when remember knows no status --local, as a remember older than it
// does: only its full status tells whether the user joined it.
var ErrNoLocalStatus = errors.New("REMEMBER_NO_LOCAL_STATUS")

// Status tells whether remember is installed, and what it is for the user ctx carries. The
// remember of a shell answers for its user; any other answers a request that names no user without
// running remember for anyone.
func (c *cli) Status(ctx context.Context) tool.Status {
	path, found := c.Find(ctx)
	if !found {
		return tool.Status{
			Name: Name, Title: Title,
			Reason: "remember is neither in the PATH nor where go install puts it (go install github.com/hubloo/remember@latest)",
		}
	}
	userID, err := identity.UserFrom(ctx)
	if err != nil && !c.shell {
		return tool.Status{
			Name: Name, Title: Title, Installed: true, Path: path, Problem: tool.ProblemNotJoined,
			Reason: "the request names no user, and remember answers for the user of a request alone",
		}
	}
	home, err := c.Home(ctx, userID)
	if err != nil {
		return tool.Status{
			Name: Name, Title: Title, Installed: true, Path: path, Problem: tool.ProblemUnreachable,
			Reason: fmt.Sprintf("the home of remember of this user cannot be made: %v", err),
		}
	}
	status, err := c.StatusOf(ctx, path, userID)
	return toolStatus(path, home, status, err)
}

// toolStatus is the tool a status of the home, or the failure to read one, tells of the remember at
// path.
func toolStatus(path string, home Home, status Status, err error) tool.Status {
	st := tool.Status{Name: Name, Title: Title, Installed: true, Path: path, Version: status.Version}
	runErr, _ := errors.AsType[*RunError](err)
	switch {
	case errors.Is(err, errNoStatus) || runErr != nil && runErr.Outdated:
		st.Problem = tool.ProblemOutdated
		st.Reason = "remember prints no status hubloo reads (remember status --json): update it"
		return st
	case runErr != nil && runErr.machineCode() != "":
		st.Problem = tool.ProblemIncompatible
		st.Reason = fmt.Sprintf("remember refuses its home for this user (%s): %s tells why",
			runErr.machineCode(), statusCommand(home))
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
	case "", ProblemCredentialsRefused:
		// The person's own credentials refused hold the work of the server for them, not their
		// sessions, which remember status tells them.
	case ProblemUnreachable:
		st.Problem = tool.ProblemUnreachable
		st.Reason = fmt.Sprintf("the server of remember%s does not answer", at(status.Server))
	case ProblemIncompatible:
		st.Problem = tool.ProblemIncompatible
		st.Reason = fmt.Sprintf("the server of remember%s serves no API remember %s speaks: update the older of the two",
			at(status.Server), status.Version)
	default:
		// A problem this service does not know yet keeps it from using Remember, as the app reads a
		// problem it does not know.
		st.Problem = tool.ProblemIncompatible
		st.Reason = fmt.Sprintf("remember %s tells a problem hubloo does not know (%s): update the older of the two",
			status.Version, status.Problem)
	}
	return st
}

// at names the server at address in a sentence; nothing when the address is unknown.
func at(address string) string {
	if address == "" {
		return ""
	}
	return " at " + address
}

// statusCommand is the remember status that tells, from a shell, what remember says of home.
func statusCommand(home Home) string {
	if home.Dir == "" {
		return "remember status"
	}
	return HomeVariable + "=" + home.Dir + " remember status"
}
