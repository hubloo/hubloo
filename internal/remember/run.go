package remember

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/userenv"
)

// executable is the name of the program of Remember.
const executable = "remember"

// homesDir is the folder of the data directory that holds the homes of the users other than the
// default one, one per user, named after the user.
const homesDir = "remember"

// waitDelay is how long a run waits for the outputs of remember once its context is done: a child
// that keeps them open would otherwise hold the run past its time.
const waitDelay = time.Second

// maxStderr bounds what a run keeps of the stderr of remember, to find the stable code of a
// failure in it.
const maxStderr = 64 << 10

// RunError is a run of remember that failed: it did not start, or exited with a code other than 0.
// It carries the exit code and the stable codes remember printed among those it knows, never what
// it printed: an error of remember may quote what it was given.
type RunError struct {
	// ExitCode is the code remember exited with; -1 when it did not exit, as when it did not start
	// or was killed.
	ExitCode int
	// Codes are the stable codes of Remember its stderr holds, among those this package knows.
	Codes []string
	// Outdated tells that remember knows no command or flag it was given, as a remember older than
	// what the service asks of it.
	Outdated bool
	// UnknownFlags are the flags it was given that remember says it does not know.
	UnknownFlags []string
	err          error
}

// Error says how remember ended, and the codes it printed.
func (e *RunError) Error() string {
	if len(e.Codes) == 0 {
		return fmt.Sprintf("remember failed: %v", e.err)
	}
	return fmt.Sprintf("remember failed (%s): %v", strings.Join(e.Codes, ", "), e.err)
}

// Unwrap is the error of the process.
func (e *RunError) Unwrap() error { return e.err }

// Has tells whether remember printed code.
func (e *RunError) Has(code string) bool { return slices.Contains(e.Codes, code) }

// machineCodes are the codes of remember for a problem of the machine itself, which neither a new
// code nor a server that answers mends: its home, its key, its pairing.
var machineCodes = []string{
	"INVALID_HOME", "INVALID_KEY", "KEY_EXPOSED", "INVALID_PAIRING", "PAIRING_EXPOSED", "FOREIGN_SERVER",
}

// knownCodes are the stable codes of the errors of remember this package acts on, as remember
// prints them: a code refused, a server out of reach, credentials refused, a problem of the
// machine.
var knownCodes = append([]string{
	"INVALID_PAIRING_CODE", "PAIRING_REFUSED", "RATE_LIMITED", "INVALID_ARGUMENT", "UNSUPPORTED_MODE",
	"UNAUTHENTICATED", "UNREACHABLE", "INCOMPATIBLE_API", "UNAVAILABLE",
	"BASE_URL_REFUSED", "BASE_URL_IN_CLEAR", "BASE_URL_UNRESOLVED", "EMPTY_KEY",
}, machineCodes...)

// machineCode returns the first code of a problem of the machine runErr holds; empty for none.
func (e *RunError) machineCode() string {
	for _, code := range machineCodes {
		if e.Has(code) {
			return code
		}
	}
	return ""
}

// Find returns the first remember of the PATH of the agents, then of where go install puts it.
func (c *cli) Find(ctx context.Context) (string, bool) {
	return userenv.FindInstalled(c.sys, c.env.Environ(ctx), c.home, executable)
}

// FindNow is Find in the environment of the agents known now.
func (c *cli) FindNow(context.Context) (string, bool) {
	return userenv.FindInstalled(c.sys, c.env.EnvironNow(), c.home, executable)
}

// Home returns the home of userID: the one of a shell for the default user, else a folder of the
// data directory named after the user, private to the account of the service.
func (c *cli) Home(ctx context.Context, userID string) (Home, error) {
	isDefault, err := c.isDefault(ctx, userID)
	if err != nil {
		return Home{}, err
	}
	if isDefault {
		return Home{}, nil
	}
	if userID == "" || userID != filepath.Base(userID) || strings.HasPrefix(userID, ".") {
		return Home{}, fmt.Errorf("the user %q names no folder", userID)
	}
	dir := filepath.Join(c.dataDir, homesDir, userID)
	for _, d := range []string{filepath.Dir(dir), dir} {
		if err := os.Mkdir(d, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
			return Home{}, fmt.Errorf("make the home of remember: %w", err)
		}
		// A folder made before, or under another umask, is made private all the same: the home
		// holds the key of the user on their server.
		if err := os.Chmod(d, 0o700); err != nil { //nolint:gosec // a folder its owner alone searches
			return Home{}, fmt.Errorf("make the home of remember private: %w", err)
		}
	}
	return Home{Dir: dir}, nil
}

// errNoDefaultUser is returned by a remember of the service that is not told the default user: it
// runs for nobody rather than take someone for them.
var errNoDefaultUser = errors.New("the default user is unknown")

// isDefault tells whether userID is the default user: always for the remember of a shell.
func (c *cli) isDefault(ctx context.Context, userID string) (bool, error) {
	if c.shell {
		return true, nil
	}
	if c.defaultUser == nil {
		return false, errNoDefaultUser
	}
	known, err := c.defaultUserID(ctx)
	if err != nil {
		return false, err
	}
	return userID == known, nil
}

// defaultUserID returns the default user, found once: it never changes.
func (c *cli) defaultUserID(ctx context.Context) (string, error) {
	c.mu.Lock()
	known := c.defaultID
	c.mu.Unlock()
	if known != "" {
		return known, nil
	}
	found, err := c.defaultUser(ctx)
	if err != nil {
		return "", fmt.Errorf("find the default user: %w", err)
	}
	c.mu.Lock()
	c.defaultID = found
	c.mu.Unlock()
	return found, nil
}

// Run runs remember for userID, in its home, with the environment of the agents.
func (c *cli) Run(ctx context.Context, userID string, cmd Command) ([]byte, error) {
	home, err := c.Home(ctx, userID)
	if err != nil {
		return nil, err
	}
	environ := c.env.Environ(ctx)
	path, found := userenv.FindInstalled(c.sys, environ, c.home, executable)
	if !found {
		return nil, ErrNotFound
	}
	return runIn(ctx, path, home, environ, cmd)
}

// runAt runs the remember at path for userID, in its home, with the environment of the agents
// known now, which never waits for the login shell of the user: the caller found that remember,
// and keeps what it tells against it.
func (c *cli) runAt(ctx context.Context, path, userID string, cmd Command) ([]byte, error) {
	if path == "" {
		return nil, ErrNotFound
	}
	home, err := c.Home(ctx, userID)
	if err != nil {
		return nil, err
	}
	return runIn(ctx, path, home, c.env.EnvironNow(), cmd)
}

// runIn runs the remember at path in home, with environ.
func runIn(ctx context.Context, path string, home Home, environ []string, cmd Command) ([]byte, error) {
	vars := maps.Clone(cmd.Env)
	if vars == nil {
		vars = map[string]string{}
	}
	maps.Copy(vars, home.Env())
	return run(ctx, path, withVariables(environ, vars), cmd)
}

// run runs remember at path in environ.
func run(ctx context.Context, path string, environ []string, cmd Command) ([]byte, error) {
	process := exec.CommandContext(ctx, path, cmd.Args...) //nolint:gosec // remember, found as the agents find it
	process.Env = environ
	process.Stdin = bytes.NewReader(cmd.Stdin)
	process.WaitDelay = waitDelay
	var stdout bytes.Buffer
	stderr := &capped{max: maxStderr}
	process.Stdout, process.Stderr = &stdout, stderr
	if err := process.Run(); err != nil {
		exitCode := -1
		if exit, ok := errors.AsType[*exec.ExitError](err); ok {
			exitCode = exit.ExitCode()
		}
		if ctxErr := ctx.Err(); ctxErr != nil {
			err = fmt.Errorf("%w: %w", ctxErr, err)
		}
		return stdout.Bytes(), &RunError{
			ExitCode: exitCode, Codes: codesIn(stderr.Bytes()), Outdated: unknownIn(stderr.Bytes()),
			UnknownFlags: unknownFlagsIn(stderr.Bytes(), cmd.Args), err: err,
		}
	}
	return stdout.Bytes(), nil
}

// codesIn returns the codes of knownCodes text holds, as whole words, in the order of knownCodes.
func codesIn(text []byte) []string {
	words := map[string]bool{}
	for _, word := range strings.FieldsFunc(string(text), func(r rune) bool {
		return (r < 'A' || r > 'Z') && r != '_'
	}) {
		words[word] = true
	}
	var codes []string
	for _, code := range knownCodes {
		if words[code] {
			codes = append(codes, code)
		}
	}
	return codes
}

// unknownPhrases are what the command line of remember prints for a command or a flag it does not
// know.
var unknownPhrases = []string{"unknown command", "unknown flag", "unknown shorthand flag"}

// unknownIn tells whether text says that remember knows no command or flag it was given.
func unknownIn(text []byte) bool {
	return slices.ContainsFunc(unknownPhrases, func(phrase string) bool { return bytes.Contains(text, []byte(phrase)) })
}

// unknownFlag is what the command line of remember prints before a flag it does not know.
const unknownFlag = "unknown flag: "

// unknownFlagsIn returns the flags of args that text says remember does not know, each named whole:
// remember that knows no --local says so of --local, not of --localized.
func unknownFlagsIn(text []byte, args []string) []string {
	var flags []string
	for _, arg := range args {
		if !strings.HasPrefix(arg, "--") {
			continue
		}
		for rest := text; ; {
			at := bytes.Index(rest, []byte(unknownFlag+arg))
			if at < 0 {
				break
			}
			rest = rest[at+len(unknownFlag)+len(arg):]
			if len(rest) == 0 || !partOfFlag(rest[0]) {
				flags = append(flags, arg)
				break
			}
		}
	}
	return flags
}

// partOfFlag tells whether b may continue the name of a flag.
func partOfFlag(b byte) bool {
	return b == '-' || b == '_' || b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z' || b >= '0' && b <= '9'
}

// withVariables returns environ with the variables of vars set over it.
func withVariables(environ []string, vars map[string]string) []string {
	if len(vars) == 0 {
		return environ
	}
	out := make([]string, 0, len(environ)+len(vars))
	for _, entry := range environ {
		key, _, _ := strings.Cut(entry, "=")
		if _, over := vars[key]; !over {
			out = append(out, entry)
		}
	}
	for _, key := range slices.Sorted(maps.Keys(vars)) {
		out = append(out, key+"="+vars[key])
	}
	return out
}

// capped keeps the first max bytes written to it.
type capped struct {
	max int
	buf bytes.Buffer
}

func (c *capped) Write(p []byte) (int, error) {
	if room := c.max - c.buf.Len(); room > 0 {
		c.buf.Write(p[:min(len(p), room)])
	}
	return len(p), nil
}

func (c *capped) Bytes() []byte { return c.buf.Bytes() }
