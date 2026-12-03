// Package install installs the service of this machine without the app, for a Mac without a
// screen (docs/remote.md): its binaries in a folder of the account, and a job of the account that
// keeps them running in the graphical session the Mac keeps open, with the configuration of its
// network.
package install

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/hubloo/hubloo/internal/config"
	"github.com/hubloo/hubloo/pkg/kit/system"
	"github.com/hubloo/hubloo/pkg/version"
)

const (
	// Label is the label of the job of the service: the one the app registers its own service
	// under, and the one hubloo install defines. launchd holds one job per label in the session of
	// an account, so hubloo install refuses to replace the service of the app.
	Label = "com.hubloo.service"
	// DefaultAddress is where the network listener listens without HUBLOO_NETWORK_ADDRESS.
	DefaultAddress = ":7443"
	// ServiceIdentifier is the code signing identifier of the service.
	ServiceIdentifier = "com.hubloo.service"
	// RunnerIdentifier is the code signing identifier of the runner.
	RunnerIdentifier = "com.hubloo.runner"
	// ServiceName is the name of the binary of the service, in the archive and once installed.
	ServiceName = "hubloo"
	// RunnerName is the name of the binary of the runner, in the archive and once installed.
	RunnerName = "hubloo-runner"
	// PreviousSuffix ends the name of an installed binary hubloo update keeps aside while it
	// replaces it.
	PreviousSuffix = ".previous"
)

// The variables of the environment of the service that hold its network (docs/remote.md).
const (
	envNetwork   = "HUBLOO_NETWORK"
	envAddress   = "HUBLOO_NETWORK_ADDRESS"
	envPublicURL = "HUBLOO_PUBLIC_URL"
)

const (
	// startTimeout bounds the wait for a service to say it listens.
	startTimeout = time.Minute
	// pollInterval is how often the log is read while waiting.
	pollInterval = 200 * time.Millisecond
)

var (
	// ErrNotInstalled is returned when no service was installed by hubloo install.
	ErrNotInstalled = errors.New("NOT_INSTALLED")
	// ErrAppService is returned when the app registered its own service on this machine.
	ErrAppService = errors.New("APP_SERVICE")
	// ErrUnsupported is returned on a system without launchd.
	ErrUnsupported = errors.New("UNSUPPORTED")
	// ErrInvalidNetwork is returned for a network configuration the service would refuse.
	ErrInvalidNetwork = errors.New("INVALID_NETWORK")
	// ErrNotStarted is returned when the service does not say it listens.
	ErrNotStarted = errors.New("NOT_STARTED")
	// ErrNotDefined is returned by a ServiceManager for a label it holds no definition of.
	ErrNotDefined = errors.New("NOT_DEFINED")
)

// Mode is how the service opens its network listener.
type Mode string

// The modes of docs/remote.md.
const (
	ModeOff        Mode = "off"
	ModeMTLS       Mode = "mtls"
	ModeCloudflare Mode = "cloudflare"
)

// Network is the configuration of the network listener of the service, as its environment
// carries it.
type Network struct {
	Mode Mode
	// Address is where the listener listens; empty for DefaultAddress.
	Address string
	// PublicURL is where the apps reach the listener, written in the pairing codes.
	PublicURL string
}

// Validate refuses a configuration the service could not run with.
func (n Network) Validate() error {
	switch n.Mode {
	case ModeOff, "":
		if n.Address != "" || n.PublicURL != "" {
			return fmt.Errorf("an address or a public URL needs --network mtls or cloudflare: %w", ErrInvalidNetwork)
		}
		return nil
	case ModeMTLS, ModeCloudflare:
	default:
		return fmt.Errorf("the network is off, mtls or cloudflare, not %q: %w", n.Mode, ErrInvalidNetwork)
	}
	if n.Address != "" {
		port, err := config.NetworkAddressPort(n.Address)
		if err != nil {
			return fmt.Errorf("the address is host:port or :port, the port a number up to 65535, not %q: %w",
				n.Address, ErrInvalidNetwork)
		}
		// The service takes the port 0, for its tests, and listens on a port the system picks, where
		// no app would find it.
		if port == "0" {
			return fmt.Errorf("the port of the address is where the apps reach the service, not 0: %w", ErrInvalidNetwork)
		}
	}
	if n.PublicURL != "" {
		u, err := url.Parse(n.PublicURL)
		if err != nil || u.Scheme != "https" || u.Host == "" {
			return fmt.Errorf("the public URL is an https URL, not %q: %w", n.PublicURL, ErrInvalidNetwork)
		}
	}
	return nil
}

// ListenAddress is where the listener listens, the default filled in.
func (n Network) ListenAddress() string {
	if n.Address == "" {
		return DefaultAddress
	}
	return n.Address
}

// Off tells whether the service opens no network listener.
func (n Network) Off() bool {
	return n.Mode == ModeOff || n.Mode == ""
}

// Environment is the environment that gives the service this network: nothing when it is off.
func (n Network) Environment() map[string]string {
	env := map[string]string{}
	if n.Off() {
		return env
	}
	env[envNetwork] = string(n.Mode)
	if n.Address != "" {
		env[envAddress] = n.Address
	}
	if n.PublicURL != "" {
		env[envPublicURL] = n.PublicURL
	}
	return env
}

// String describes the network for the messages of the commands.
func (n Network) String() string {
	if n.Off() {
		return "off: the service listens on its socket only"
	}
	described := fmt.Sprintf("%s on %s", n.Mode, n.ListenAddress())
	if n.Mode == ModeCloudflare {
		described = fmt.Sprintf("%s on 127.0.0.1, port of %s", n.Mode, n.ListenAddress())
	}
	if n.PublicURL == "" {
		return described + ", no public URL: hubloo pair makes no code until --public-url gives one"
	}
	return described + ", reached at " + n.PublicURL
}

// NetworkOf reads the network an environment gives the service.
func NetworkOf(env map[string]string) Network {
	mode := Mode(env[envNetwork])
	if mode == "" {
		mode = ModeOff
	}
	return Network{Mode: mode, Address: env[envAddress], PublicURL: env[envPublicURL]}
}

// Job is the definition of a job of the account: launchd starts it as soon as it is loaded and
// starts it again whenever it exits.
type Job struct {
	Label string
	// Program is the absolute path of the executable.
	Program string
	// Arguments follow the name of the program.
	Arguments []string
	// Environment is added to the environment launchd gives the job.
	Environment map[string]string
	// LogPath receives what the job writes on its stdout and its stderr: an absolute path, since
	// launchd expands no ~.
	LogPath string
}

// Registration is how launchd holds the job of a label.
type Registration struct {
	// Loaded tells whether launchd holds a job of the label.
	Loaded bool
	// FromDefinition tells whether that job was loaded from the definition the ServiceManager
	// writes; false for a job an app registered.
	FromDefinition bool
	// Running tells whether the program of the job runs.
	Running bool
	// App is the bundle identifier of the app that registered the job, when an app did.
	App string
}

// Foreign tells whether launchd holds a job of the label that the ServiceManager did not define.
func (r Registration) Foreign() bool {
	return r.Loaded && !r.FromDefinition
}

// registrant names who registered a foreign job, for the messages.
func (r Registration) registrant() string {
	if r.App == "" {
		return "another program"
	}
	return "the app " + r.App
}

// ServiceManager defines, starts and stops the jobs of the account.
type ServiceManager interface {
	// Define writes the definition of job, replacing the one of its label.
	Define(ctx context.Context, job Job) error
	// Definition returns the definition of the job of label, or ErrNotDefined.
	Definition(ctx context.Context, label string) (Job, error)
	// Undefine removes the definition of the job of label; it does nothing without one.
	Undefine(ctx context.Context, label string) error
	// Start loads the defined job of label, which starts it.
	Start(ctx context.Context, label string) error
	// Stop unloads the job of label, which stops it, however it was loaded; it does nothing when
	// none is.
	Stop(ctx context.Context, label string) error
	// Terminate asks the running program of the loaded job of label to stop, which launchd starts
	// again since it keeps the job alive; it does nothing when the program does not run.
	Terminate(ctx context.Context, label string) error
	// Kickstart starts the program of the loaded job of label, which does not run.
	Kickstart(ctx context.Context, label string) error
	// Registration says how launchd holds the job of label.
	Registration(ctx context.Context, label string) (Registration, error)
	// Path names where the definition of the job of label is kept, for the messages.
	Path(label string) string
}

// NewServiceManager returns the ServiceManager of the account of uid, whose home is home.
type NewServiceManager func(home string, uid int, sys system.System) ServiceManager

// Installer installs the service of this machine as a job of the account.
type Installer interface {
	// Install copies the running binaries into Dir, defines the job Label that runs them with the
	// network, starts it and waits until it listens. It refuses where the app registered its own
	// service, unless force, which replaces it.
	Install(ctx context.Context, network Network, force bool, w io.Writer) error
	// Uninstall stops the job it defined, removes its definition and the binaries, and keeps the
	// data. It leaves alone a service the app registered.
	Uninstall(ctx context.Context, w io.Writer) error
	// Installed returns the network of the installed service, or ErrNotInstalled.
	Installed(ctx context.Context) (Network, error)
	// State says how the installed service stands, and fails with ErrNotInstalled without one, or
	// with ErrAppService when the app registered the label of its job.
	State(ctx context.Context) (State, error)
	// Restart restarts the installed service, its job kept loaded, or starts it when it does not
	// run, and waits until it listens.
	Restart(ctx context.Context, w io.Writer) error
}

// State is how the installed service stands.
type State struct {
	Network Network
	// Loaded tells whether launchd holds its job.
	Loaded bool
	// Running tells whether the service runs.
	Running bool
}

// Dir is the folder hubloo install puts the binaries in, under home.
func Dir(home string) string {
	return filepath.Join(home, ".local", "opt", "hubloo")
}

// LogPath is the log file of the installed service, under home: the one of the service of the
// app.
func LogPath(home string) string {
	return filepath.Join(home, "Library", "Logs", "Hubloo", "hubloo.log")
}

type installer struct {
	manager ServiceManager
	sys     system.System
	home    string
	goos    string
	timeout time.Duration
	poll    time.Duration
}

// New returns the Installer of the account running the command, whose jobs newManager defines.
func New(newManager NewServiceManager) (Installer, error) {
	sys := system.New()
	home, err := sys.HomeDir()
	if err != nil {
		return nil, fmt.Errorf("find the home directory: %w", err)
	}
	return NewInstaller(newManager(home, os.Getuid(), sys), sys, home), nil
}

// NewInstaller returns the Installer of the account whose home is home: it defines the job with
// manager, and finds the running binaries with sys.
func NewInstaller(manager ServiceManager, sys system.System, home string) Installer {
	return &installer{
		manager: manager, sys: sys, home: home, goos: runtime.GOOS, timeout: startTimeout, poll: pollInterval,
	}
}

func (i *installer) Install(ctx context.Context, network Network, force bool, w io.Writer) error {
	if err := network.Validate(); err != nil {
		return err
	}
	if i.goos != "darwin" {
		return fmt.Errorf("hubloo install defines a job of launchd, on macOS only: %w", ErrUnsupported)
	}
	registration, err := i.manager.Registration(ctx, Label)
	if err != nil {
		return fmt.Errorf("look for the service of the app: %w", err)
	}
	if registration.Foreign() && !force {
		return fmt.Errorf("%s registered the service of this Mac (%s): hubloo install is for a Mac without the app; "+
			"--force replaces it, until the app registers it again: %w", registration.registrant(), Label, ErrAppService)
	}
	service, runner, err := i.runningBinaries()
	if err != nil {
		return err
	}
	dir := Dir(i.home)
	if err := os.MkdirAll(dir, 0o755); err != nil { //nolint:gosec // binaries any account may run
		return fmt.Errorf("create %s: %w", dir, err)
	}
	// The job keeps running the old binaries, and launchd would start it again between the copy of
	// the service and the one of the runner; a job of the app holds the label.
	if err := i.manager.Stop(ctx, Label); err != nil {
		return fmt.Errorf("stop the service running before: %w", err)
	}
	program := filepath.Join(dir, ServiceName)
	if err := installFile(service, program); err != nil {
		return err
	}
	if err := installFile(runner, filepath.Join(dir, RunnerName)); err != nil {
		return err
	}
	logPath := LogPath(i.home)
	if err := os.MkdirAll(filepath.Dir(logPath), 0o700); err != nil {
		return fmt.Errorf("create the folder of the logs: %w", err)
	}
	job := Job{
		Label: Label, Program: program, Arguments: []string{"serve", "--log-file", logPath},
		Environment: network.Environment(), LogPath: logPath,
	}
	if err := i.manager.Define(ctx, job); err != nil {
		return fmt.Errorf("define the job %s: %w", Label, err)
	}
	lines := []string{
		fmt.Sprintf("installed hubloo %s in %s", version.Version, dir),
		fmt.Sprintf("job %s: %s", Label, i.manager.Path(Label)),
		"logs: " + logPath,
		"network: " + network.String(),
	}
	if registration.Foreign() {
		lines = append(lines, fmt.Sprintf("warning: replaced the service %s registered, until it registers it again",
			registration.registrant()))
	}
	if err := writeLines(w, lines...); err != nil {
		return err
	}
	return i.start(ctx, network, w, func() error { return i.manager.Start(ctx, Label) })
}

// runningBinaries returns the path of the running service, its links resolved, and of the runner
// next to it.
func (i *installer) runningBinaries() (string, string, error) {
	service, err := i.sys.Executable()
	if err != nil {
		return "", "", fmt.Errorf("find the running binary: %w", err)
	}
	if service, err = i.sys.EvalSymlinks(service); err != nil {
		return "", "", fmt.Errorf("find the running binary: %w", err)
	}
	runner := filepath.Join(filepath.Dir(service), RunnerName)
	if !i.sys.IsExecutable(runner) {
		return "", "", fmt.Errorf("no %s next to %s: install from the folder of the archive, which holds both", RunnerName, service)
	}
	return service, runner, nil
}

// start runs launch, which starts the job, and waits until its log says the service listens.
func (i *installer) start(ctx context.Context, network Network, w io.Writer, launch func() error) error {
	logPath := LogPath(i.home)
	from, err := logMark(logPath)
	if err != nil {
		return err
	}
	if err := launch(); err != nil {
		return fmt.Errorf("start the job %s: %w", Label, err)
	}
	waitCtx, cancel := context.WithTimeout(ctx, i.timeout)
	defer cancel()
	addresses, err := waitListening(waitCtx, logPath, from, !network.Off(), i.poll)
	if err != nil {
		return fmt.Errorf("%w; launchd keeps starting it again, so fix the cause then run hubloo install again, or hubloo uninstall", err)
	}
	return writeLines(w, "listening on "+strings.Join(addresses, " and "))
}

func (i *installer) Uninstall(ctx context.Context, w io.Writer) error {
	registration, err := i.manager.Registration(ctx, Label)
	if err != nil {
		return fmt.Errorf("look for the job %s: %w", Label, err)
	}
	if registration.Foreign() {
		if err := writeLines(w, fmt.Sprintf("left alone the service %s registered", registration.registrant())); err != nil {
			return err
		}
	} else if err := i.manager.Stop(ctx, Label); err != nil {
		return fmt.Errorf("stop the job %s: %w", Label, err)
	}
	if err := i.manager.Undefine(ctx, Label); err != nil {
		return fmt.Errorf("remove the job %s: %w", Label, err)
	}
	dir := Dir(i.home)
	// An update cut off leaves the binaries it kept aside, and the folder it unpacked into.
	staged, _ := filepath.Glob(filepath.Join(dir, ".update-*"))
	for _, path := range staged {
		_ = os.RemoveAll(path)
	}
	for _, name := range []string{ServiceName, RunnerName, ServiceName + PreviousSuffix, RunnerName + PreviousSuffix} {
		if err := os.Remove(filepath.Join(dir, name)); err != nil && !errors.Is(err, fs.ErrNotExist) {
			return fmt.Errorf("remove %s: %w", name, err)
		}
	}
	// The folder goes once empty; something of the user's in it stays.
	_ = os.Remove(dir)
	return writeLines(w,
		fmt.Sprintf("removed the job %s and the binaries of %s", Label, dir),
		"kept the data of the service and its logs, "+LogPath(i.home))
}

func (i *installer) Installed(ctx context.Context) (Network, error) {
	job, err := i.manager.Definition(ctx, Label)
	if errors.Is(err, ErrNotDefined) {
		return Network{}, fmt.Errorf("no job %s: %w", Label, ErrNotInstalled)
	}
	if err != nil {
		return Network{}, fmt.Errorf("read the job %s: %w", Label, err)
	}
	return NetworkOf(job.Environment), nil
}

func (i *installer) State(ctx context.Context) (State, error) {
	network, err := i.Installed(ctx)
	if err != nil {
		return State{}, err
	}
	registration, err := i.manager.Registration(ctx, Label)
	if err != nil {
		return State{}, fmt.Errorf("look for the job %s: %w", Label, err)
	}
	if registration.Foreign() {
		return State{}, fmt.Errorf("%s registered the service of this Mac (%s): %w", registration.registrant(), Label,
			ErrAppService)
	}
	return State{Network: network, Loaded: registration.Loaded, Running: registration.Running}, nil
}

// Restart keeps the job loaded while the service restarts: an interruption of the command, or a
// command run from a session the stopping service ends, leaves launchd to start the service again.
func (i *installer) Restart(ctx context.Context, w io.Writer) error {
	state, err := i.State(ctx)
	if err != nil {
		return err
	}
	launch := func() error { return i.manager.Terminate(ctx, Label) }
	switch {
	case !state.Loaded:
		// A job booted out by hand stays out until loaded again.
		launch = func() error { return i.manager.Start(ctx, Label) }
	case !state.Running:
		launch = func() error { return i.manager.Kickstart(ctx, Label) }
	}
	return i.start(ctx, state.Network, w, launch)
}

// installFile copies src to dst as a new file, never over the old one: the kernel kills a running
// program whose file then holds other code. Nothing is copied when both are the same file, as
// when the installed binary installs again.
func installFile(src, dst string) error {
	if from, err := os.Stat(src); err == nil {
		if to, err := os.Stat(dst); err == nil && os.SameFile(from, to) {
			return nil
		}
	}
	in, err := os.Open(src) //nolint:gosec // the running binary, or the runner next to it
	if err != nil {
		return fmt.Errorf("open %s: %w", src, err)
	}
	defer func() { _ = in.Close() }()
	if err := ReplaceFile(dst, in); err != nil {
		return fmt.Errorf("install %s: %w", filepath.Base(dst), err)
	}
	return nil
}

// ReplaceFile writes r to a new executable file next to dst, then renames it over dst, so that
// dst holds either the old binary or the new one whole.
func ReplaceFile(dst string, r io.Reader) error {
	tmp, err := os.CreateTemp(filepath.Dir(dst), "."+filepath.Base(dst)+"-*")
	if err != nil {
		return fmt.Errorf("create a file next to %s: %w", dst, err)
	}
	defer func() { _ = os.Remove(tmp.Name()) }()
	if _, err := io.Copy(tmp, r); err != nil {
		_ = tmp.Close()
		return fmt.Errorf("write %s: %w", tmp.Name(), err)
	}
	if err := tmp.Chmod(0o755); err != nil { //nolint:gosec // an executable any account may run
		_ = tmp.Close()
		return fmt.Errorf("make %s executable: %w", tmp.Name(), err)
	}
	if err := tmp.Close(); err != nil {
		return fmt.Errorf("write %s: %w", tmp.Name(), err)
	}
	if err := os.Rename(tmp.Name(), dst); err != nil {
		return fmt.Errorf("replace %s: %w", dst, err)
	}
	return nil
}

func writeLines(w io.Writer, lines ...string) error {
	for _, line := range lines {
		if _, err := fmt.Fprintln(w, line); err != nil {
			return fmt.Errorf("write the report: %w", err)
		}
	}
	return nil
}
