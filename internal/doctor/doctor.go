// Package doctor checks that the service of this machine can run sessions: the service answers,
// claude is found, compatible and logged in, the runner is found, and the data directory is
// private; whether the tools of the machine, such as Colony, are used, and why not; and how people
// reach it: its network, whether its port listens, the certificate of mtls and the cloudflared of
// cloudflare. It also reads the versions of the runner and of claude that `hubloo version` prints.
package doctor

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"net/http"
	"os"
	"regexp"
	"time"

	"github.com/rs/zerolog"
	"github.com/spf13/cobra"

	"github.com/hubloo/hubloo/internal/api"
	"github.com/hubloo/hubloo/internal/compat"
	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/internal/install"
	"github.com/hubloo/hubloo/internal/remember"
	"github.com/hubloo/hubloo/internal/runner"
	"github.com/hubloo/hubloo/internal/tool"
	worksitecolony "github.com/hubloo/hubloo/internal/worksite/colony"
	"github.com/hubloo/hubloo/internal/workspace/gitcli"
	kitconfig "github.com/hubloo/hubloo/pkg/kit/config"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// checkTimeout bounds each check, so that a hung service or executable cannot hang the doctor.
const checkTimeout = 10 * time.Second

// ErrChecksFailed is returned when a check that prevents sessions from running fails.
var ErrChecksFailed = errors.New("CHECKS_FAILED")

// ServiceProbe asks the service of this machine for its health.
type ServiceProbe interface {
	// Health returns the health the service answers.
	Health(ctx context.Context) (api.Health, error)
	// Address names where the service is asked, for the report.
	Address() string
}

// Installation tells how hubloo install installed the service of this machine, if it did: the
// network the service runs with is in the environment of its job, which the shell of the doctor
// does not share.
type Installation interface {
	// Installed returns the network of the service hubloo install installed, or
	// install.ErrNotInstalled.
	Installed(ctx context.Context) (install.Network, error)
}

// Tools tells what each tool of the machine is: tool.Tools.
type Tools interface {
	// Statuses tells what each tool is on the machine now, installed or not.
	Statuses(ctx context.Context) []tool.Status
}

// Doctor runs the checks of the machine.
type Doctor interface {
	// Run writes one line per check to w and returns ErrChecksFailed when a blocking check fails.
	Run(ctx context.Context, w io.Writer) error
}

type doctor struct {
	dataDir      string
	service      ServiceProbe
	checker      compat.Checker
	runners      runner.Locator
	sys          system.System
	installation Installation
	tools        Tools
}

// NewDoctor returns the Doctor checking the service, claude and its login, the runner, the data
// directory of the configuration, the tools of the machine, and the network of the installation;
// sys runs claude to ask for its login, and looks for cloudflared.
func NewDoctor(
	cfg config.Config, service ServiceProbe, checker compat.Checker, runners runner.Locator, sys system.System,
	installation Installation, tools Tools,
) Doctor {
	return &doctor{
		dataDir: cfg.DataDir, service: service, checker: checker, runners: runners, sys: sys,
		installation: installation, tools: tools,
	}
}

// check is one line of the report.
type check struct {
	name string
	run  func(context.Context) result
}

// result is the outcome of one check.
type result struct {
	ok bool
	// skipped is a check that could not run because of one that failed before it: it fails
	// nothing more.
	skipped bool
	detail  string
}

func passed(format string, args ...any) result {
	return result{ok: true, detail: fmt.Sprintf(format, args...)}
}

func failed(format string, args ...any) result {
	return result{detail: fmt.Sprintf(format, args...)}
}

func (d *doctor) Run(ctx context.Context, w io.Writer) error {
	// The claude the check of claude found, whose login is checked next; empty when none was.
	var claude string
	checks := []check{
		{"service", d.checkService},
		{"claude", func(ctx context.Context) result {
			res, path := d.checkClaude(ctx)
			claude = path
			return res
		}},
		{"login", func(ctx context.Context) result { return d.checkLogin(ctx, claude) }},
		{"runner", d.checkRunner},
		{"data", d.checkDataDir},
		// The database and the key of the service get their checks with the bricks that bring them.
	}
	checks = append(checks, d.toolChecks(ctx)...)
	checks = append(checks, d.networkChecks(ctx)...)
	failures := 0
	for _, check := range checks {
		checkCtx, cancel := context.WithTimeout(ctx, checkTimeout)
		res := check.run(checkCtx)
		cancel()
		mark := "✓"
		switch {
		case res.skipped:
			mark = "-"
		case !res.ok:
			mark = "✗"
			failures++
		}
		if _, err := fmt.Fprintf(w, "%s %-8s %s\n", mark, check.name, res.detail); err != nil {
			return fmt.Errorf("write the report: %w", err)
		}
	}
	if failures > 0 {
		return fmt.Errorf("%d of %d checks failed: %w", failures, len(checks), ErrChecksFailed)
	}
	return nil
}

func (d *doctor) checkService(ctx context.Context) result {
	health, err := d.service.Health(ctx)
	if err != nil {
		return failed("does not answer on %s: %v", d.service.Address(), err)
	}
	return passed("answers on %s (version %s)", d.service.Address(), health.Version)
}

// checkClaude checks the claude of the machine, and returns its path when it found one.
func (d *doctor) checkClaude(ctx context.Context) (result, string) {
	report, err := d.checker.Check(ctx)
	return claudeResult(report, err), report.ClaudePath
}

func claudeResult(report compat.Report, err error) result {
	if err != nil && report.ClaudeVersion != "" && runnerFault(err) {
		// The runner line reports what is wrong with the runner; claude itself was found.
		return passed("%s at %s, not compared: the runner cannot tell its tested version",
			report.ClaudeVersion, report.ClaudePath)
	}
	if err != nil && report.ClaudeVersion != "" {
		return failed("%s at %s cannot be compared: %v", report.ClaudeVersion, report.ClaudePath, err)
	}
	if err != nil {
		return failed("cannot be checked: %v", err)
	}
	switch report.Status {
	case compat.StatusNotFound:
		return failed("not found in PATH nor where its installers put it: install Claude Code")
	case compat.StatusTooOld:
		return failed("%s at %s is older than the minimum %s: run claude update",
			report.ClaudeVersion, report.ClaudePath, report.MinimumVersion)
	case compat.StatusNewer:
		return passed("%s at %s, newer than the %s the runner was tested with",
			report.ClaudeVersion, report.ClaudePath, report.TestedVersion)
	case compat.StatusOK:
	}
	return passed("%s at %s (minimum %s, tested %s)",
		report.ClaudeVersion, report.ClaudePath, report.MinimumVersion, report.TestedVersion)
}

// authStatus is what claude auth status prints, in JSON, of the login of claude: never a
// secret, and only the fields the check reads.
type authStatus struct {
	// LoggedIn is nil from a claude whose status lacks it.
	LoggedIn    *bool  `json:"loggedIn"`
	AuthMethod  string `json:"authMethod"`
	APIProvider string `json:"apiProvider"`
}

// shellOnly says that a login seen from the shell of the doctor may not reach the service, which
// launchd starts with an environment of its own: an API key exported in the shell is one.
const shellOnly = "as seen from this shell, whose environment the service under launchd does not share"

// shortToken is the form of a value of claude auth status the doctor prints as it is.
var shortToken = regexp.MustCompile(`^[a-z_.-]{1,32}$`)

// token returns value when it is a short token, "unknown" otherwise: the doctor prints nothing
// else claude says.
func token(value string) string {
	if shortToken.MatchString(value) {
		return value
	}
	return "unknown"
}

// checkLogin asks the claude at path whether it can authenticate, logged in to an account or
// given an API key, without calling a model. Its email and its key are never read nor printed.
func (d *doctor) checkLogin(ctx context.Context, path string) result {
	if path == "" {
		return result{skipped: true, detail: "not checked without claude"}
	}
	// claude auth status exits with 1 when it is not logged in, after printing its status.
	out, runErr := d.sys.Output(ctx, path, "auth", "status", "--json")
	var status authStatus
	if err := json.Unmarshal(out, &status); err != nil {
		if runErr != nil {
			return failed("cannot be checked: claude auth status failed: %v", runErr)
		}
		return failed("cannot be checked: claude auth status printed no status: run claude update")
	}
	switch {
	case status.LoggedIn == nil:
		return failed("cannot be checked: claude auth status says nothing of the login: run claude update")
	case *status.LoggedIn:
		return passed("logged in (%s), %s", token(status.AuthMethod), shellOnly)
	case status.APIProvider != "" && status.APIProvider != "firstParty":
		return passed("uses %s, whose credentials are not checked, %s", token(status.APIProvider), shellOnly)
	}
	return failed("claude is not logged in, so sessions need either a Claude login (run claude auth login) or an API key in the settings of Hubloo")
}

// runnerFault tells whether a check of claude failed because of the runner.
func runnerFault(err error) bool {
	return errors.Is(err, runner.ErrNotFound) || errors.Is(err, runner.ErrVersionUnreadable)
}

func (d *doctor) checkRunner(ctx context.Context) result {
	info, err := d.runners.Inspect(ctx)
	if err != nil {
		return failed("%v", err)
	}
	return passed("%s at %s (tested with claude %s)", info.Version, info.Path, info.ClaudeCodeVersion)
}

// checkDataDir checks that the data directory exists, that only its owner may open it, since it
// holds the key and the socket of the service, and that the service can write to it.
func (d *doctor) checkDataDir(context.Context) result {
	info, err := os.Stat(d.dataDir)
	if errors.Is(err, fs.ErrNotExist) {
		return failed("%s does not exist: start the service", d.dataDir)
	}
	if err != nil {
		return failed("%s cannot be read: %v", d.dataDir, err)
	}
	if !info.IsDir() {
		return failed("%s is not a directory", d.dataDir)
	}
	if perm := info.Mode().Perm(); perm&0o077 != 0 {
		return failed("%s is open to other users (%04o): chmod 700 it", d.dataDir, perm)
	}
	probe, err := os.CreateTemp(d.dataDir, ".doctor-*")
	if err != nil {
		return failed("%s is not writable: %v", d.dataDir, err)
	}
	_ = probe.Close()
	_ = os.Remove(probe.Name())
	return passed("%s, private to its owner", d.dataDir)
}

// toolChecks returns a check per tool of the machine, named after it, which says whether the
// service uses it and why not. None fails: without them, the sessions run as without the tool.
func (d *doctor) toolChecks(ctx context.Context) []check {
	readCtx, cancel := context.WithTimeout(ctx, checkTimeout)
	statuses := d.tools.Statuses(readCtx)
	cancel()
	checks := make([]check, 0, len(statuses))
	for _, status := range statuses {
		checks = append(checks, check{status.Name, func(context.Context) result { return toolResult(status) }})
	}
	return checks
}

func toolResult(status tool.Status) result {
	if status.Usable() && status.Account != nil {
		return passed("%s at %s, in use, for %s at %s", status.Version, status.Path, status.Account.Name, status.Account.Server)
	}
	if status.Usable() {
		return passed("%s at %s, in use", status.Version, status.Path)
	}
	where := ""
	if status.Path != "" {
		where = "at " + status.Path + ", "
	}
	return result{skipped: true, detail: fmt.Sprintf("%snot used: %s", where, status.Reason)}
}

// shellEnvironment is the environment of the shell the doctor runs in, where it looks for the tools
// the service finds in the environment of the login shell of the user.
type shellEnvironment struct{}

func (shellEnvironment) Environ(context.Context) []string { return kitconfig.Environ() }

func (shellEnvironment) EnvironNow() []string { return kitconfig.Environ() }

// localTools returns the tools of the machine as the service has them, looking for them from the
// shell of the doctor.
func localTools(cfg config.Config, sys system.System) Tools {
	log := zerolog.Nop()
	colony := worksitecolony.New(sys, shellEnvironment{}, gitcli.New(log), worksitecolony.ConnectClient, cfg, log)
	// The doctor runs as the user of the Mac, the default user, whose remember keeps its own home.
	remembered := remember.NewForShell(sys, shellEnvironment{}, cfg, log)
	return tool.NewTools([]tool.Tool{colony, remembered}, nil)
}

type socketProbe struct {
	socket string
	client *http.Client
}

// NewSocketProbe returns the ServiceProbe asking the service listening on the Unix socket at
// path.
func NewSocketProbe(path string) ServiceProbe {
	dialer := &net.Dialer{}
	return &socketProbe{socket: path, client: &http.Client{Transport: &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			return dialer.DialContext(ctx, "unix", path)
		},
	}}}
}

func (p *socketProbe) Address() string {
	return "unix:" + p.socket
}

func (p *socketProbe) Health(ctx context.Context) (api.Health, error) {
	var health api.Health
	// The host is ignored: the transport always dials the socket.
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://hubloo/v1/health", nil)
	if err != nil {
		return health, fmt.Errorf("prepare the health request: %w", err)
	}
	resp, err := p.client.Do(req)
	if err != nil {
		return health, fmt.Errorf("ask for the health: %w", err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return health, fmt.Errorf("the health answered %s", resp.Status)
	}
	if err := json.NewDecoder(resp.Body).Decode(&health); err != nil {
		return health, fmt.Errorf("read the health: %w", err)
	}
	return health, nil
}

// Command is `hubloo doctor`: it checks this machine and fails when sessions cannot run on it or
// people cannot reach it; newManager reads the job hubloo install defined.
func Command(newManager install.NewServiceManager) *cobra.Command {
	return &cobra.Command{
		Use:   "doctor",
		Short: "Check that this machine can run sessions and that people can reach it",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			cfg, err := config.Load()
			if err != nil {
				return err //nolint:wrapcheck // already says what failed
			}
			installation, err := install.New(newManager)
			if err != nil {
				return err //nolint:wrapcheck // already says what failed
			}
			sys := system.New()
			runners := runner.NewLocator(cfg, sys)
			d := NewDoctor(cfg, NewSocketProbe(cfg.SocketPath()), compat.NewChecker(sys, runners), runners, sys,
				installation, localTools(cfg, sys))
			return d.Run(cmd.Context(), cmd.OutOrStdout())
		},
	}
}
