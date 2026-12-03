package update_test

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/install"
	installmocks "github.com/hubloo/hubloo/internal/install/mocks"
	"github.com/hubloo/hubloo/internal/update"
	"github.com/hubloo/hubloo/internal/update/eddsa"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

const (
	feedURL     = "https://updates.example.com/service-appcast.xml"
	startedLogs = `{"message":"starting"}` + "\n" + `{"message":"listening","address":"unix:/data/hubloo.sock"}` + "\n"
)

// ours is the registration of the job hubloo install defined, its service running.
var ours = install.Registration{Loaded: true, FromDefinition: true, Running: true}

// machine is a home, the release 1.5.0 of a feed, and the manager of the job of the service.
type machine struct {
	r       *rig
	home    string
	feed    update.Feed
	manager *installmocks.ServiceManager
	team    string
	codeErr error
}

func newMachine(t *testing.T) *machine {
	t.Helper()
	home := t.TempDir()
	t.Setenv("HOME", home)
	r := newRig(t)
	return &machine{r: r, home: home, feed: releases{r.release}, manager: installmocks.NewServiceManager(t)}
}

// installed installs the service 1.4.0, launchd holding its job as registration says, and returns
// the path of its hubloo.
func (m *machine) installed(t *testing.T, registration install.Registration) string {
	t.Helper()
	dir := install.Dir(m.home)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	writeFile(t, filepath.Join(dir, "hubloo"), "service 1.4.0")
	writeFile(t, filepath.Join(dir, "hubloo-runner"), "runner 1.4.0")
	m.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, nil)
	m.manager.EXPECT().Registration(mock.Anything, install.Label).Return(registration, nil)
	return filepath.Join(dir, "hubloo")
}

func (m *machine) notInstalled() {
	m.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, install.ErrNotDefined)
}

// starts makes the service log that it listens once started by the call.
func (m *machine) starts(t *testing.T) func(context.Context, string) error {
	t.Helper()
	return func(context.Context, string) error {
		logPath := install.LogPath(m.home)
		require.NoError(t, os.MkdirAll(filepath.Dir(logPath), 0o700))
		return os.WriteFile(logPath, []byte(startedLogs), 0o600)
	}
}

func (m *machine) implementations(t *testing.T) update.Implementations {
	t.Helper()
	return update.Implementations{
		ServiceManager: func(string, int, system.System) install.ServiceManager { return m.manager },
		Downloader:     func() update.Downloader { return served{url: archiveURL, body: m.r.archive} },
		Feed: func(url string, _ update.Downloader, _ update.SignatureVerifier) update.Feed {
			assert.Equal(t, feedURL, url)
			return m.feed
		},
		Signatures: eddsa.New,
		Code: func(team string, _ system.System) (update.CodeVerifier, error) {
			m.team = team
			return m.r.code, m.codeErr
		},
	}
}

func (m *machine) settings() update.Settings {
	return update.Settings{FeedURL: feedURL, PublicKey: m.r.keys.public, TeamID: "ABCDE12345"}
}

func (m *machine) run(t *testing.T, settings update.Settings, options update.Options) (string, error) {
	t.Helper()
	var out bytes.Buffer
	err := update.Run(t.Context(), m.implementations(t), settings, options, &out)
	return out.String(), err
}

func TestRunUpdatesTheInstalledService(t *testing.T) {
	m := newMachine(t)
	self := m.installed(t, ours)
	m.manager.EXPECT().Terminate(mock.Anything, install.Label).RunAndReturn(m.starts(t))

	out, err := m.run(t, m.settings(), update.Options{Current: "1.4.0", Self: self})

	require.NoError(t, err)
	dir := install.Dir(m.home)
	assert.Equal(t, "service 1.5.0", read(t, filepath.Join(dir, "hubloo")))
	assert.Equal(t, "runner 1.5.0", read(t, filepath.Join(dir, "hubloo-runner")))
	assert.NoFileExists(t, filepath.Join(dir, "hubloo.previous"), "nothing is kept once the service listens")
	assert.Equal(t, "ABCDE12345", m.team)
	assert.Contains(t, out, "listening on unix:/data/hubloo.sock\n")
}

func TestRunSaysWhenTheServiceIsUpToDate(t *testing.T) {
	m := newMachine(t)
	m.notInstalled()

	out, err := m.run(t, m.settings(), update.Options{Current: "1.5.0"})

	require.NoError(t, err)
	assert.Equal(t, "hubloo 1.5.0 is up to date\n", out)
}

func TestRunStartsAnInstalledServiceThatDoesNotRun(t *testing.T) {
	m := newMachine(t)
	self := m.installed(t, install.Registration{Loaded: true, FromDefinition: true})
	m.manager.EXPECT().Kickstart(mock.Anything, install.Label).RunAndReturn(m.starts(t))

	out, err := m.run(t, m.settings(), update.Options{Current: "1.5.0", Self: self})

	require.NoError(t, err)
	assert.Equal(t, "hubloo 1.5.0 is up to date\nits service does not run: starting it\n"+
		"listening on unix:/data/hubloo.sock\n", out)
}

func TestRunOnlyChecksWhenAsked(t *testing.T) {
	t.Run("a newer release", func(t *testing.T) {
		m := newMachine(t)
		m.notInstalled()
		settings := m.settings()
		settings.TeamID = ""

		out, err := m.run(t, settings, update.Options{Current: "1.4.0", Check: true})

		require.NoError(t, err)
		assert.Equal(t, "hubloo 1.5.0 is available, this is 1.4.0: run hubloo update\n", out)
	})
	t.Run("a service that does not run", func(t *testing.T) {
		m := newMachine(t)
		m.installed(t, install.Registration{})

		out, err := m.run(t, m.settings(), update.Options{Current: "1.5.0", Self: "/elsewhere/hubloo", Check: true})

		require.NoError(t, err)
		assert.Equal(t, "hubloo 1.5.0 is up to date\nits service does not run: hubloo update starts it\n", out)
	})
}

func TestRunRefusesAHublooThatIsNotTheInstalledOne(t *testing.T) {
	m := newMachine(t)
	m.installed(t, ours)
	other := filepath.Join(t.TempDir(), "hubloo")
	writeFile(t, other, "service 1.6.0")

	_, err := m.run(t, m.settings(), update.Options{Current: "1.6.0", Self: other})

	require.ErrorIs(t, err, update.ErrNotInstalledBinary)
	assert.Contains(t, err.Error(), "run the installed hubloo, "+filepath.Join(install.Dir(m.home), "hubloo"))
}

func TestRunRefusesABuildWithoutTheSettingsOfTheUpdates(t *testing.T) {
	for name, change := range map[string]func(*update.Settings){
		"no feed": func(s *update.Settings) { s.FeedURL = "" },
		"no key":  func(s *update.Settings) { s.PublicKey = "" },
		"no team": func(s *update.Settings) { s.TeamID = "" },
	} {
		t.Run(name, func(t *testing.T) {
			m := newMachine(t)
			m.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, install.ErrNotDefined).Maybe()
			settings := m.settings()
			change(&settings)

			_, err := m.run(t, settings, update.Options{Current: "1.4.0"})

			require.ErrorIs(t, err, update.ErrNoFeed)
		})
	}
}

func TestRunFailsOnWhatItCannotMake(t *testing.T) {
	t.Run("key", func(t *testing.T) {
		m := newMachine(t)
		m.notInstalled()
		settings := m.settings()
		settings.PublicKey = "not a key"

		_, err := m.run(t, settings, update.Options{Current: "1.4.0"})

		require.ErrorIs(t, err, eddsa.ErrBadKey)
	})
	t.Run("feed", func(t *testing.T) {
		m := newMachine(t)
		m.notInstalled()
		m.feed = brokenFeed{}

		_, err := m.run(t, m.settings(), update.Options{Current: "1.4.0"})

		require.ErrorIs(t, err, update.ErrBadFeed)
	})
	t.Run("code", func(t *testing.T) {
		m := newMachine(t)
		m.notInstalled()
		m.codeErr = errors.New("no codesign")

		_, err := m.run(t, m.settings(), update.Options{Current: "1.4.0"})

		require.ErrorContains(t, err, "no codesign")
	})
	t.Run("launchd", func(t *testing.T) {
		m := newMachine(t)
		m.manager.EXPECT().Definition(mock.Anything, install.Label).Return(install.Job{}, nil)
		m.manager.EXPECT().Registration(mock.Anything, install.Label).Return(install.Registration{}, errors.New("refused"))

		_, err := m.run(t, m.settings(), update.Options{Current: "1.4.0"})

		require.ErrorContains(t, err, "look for the job com.hubloo.service: refused")
	})
	t.Run("home", func(t *testing.T) {
		m := newMachine(t)
		t.Setenv("HOME", "")

		_, err := m.run(t, m.settings(), update.Options{Current: "1.4.0"})

		require.ErrorContains(t, err, "find the home directory")
	})
}

func TestCommandReadsTheFeedOfItsFlag(t *testing.T) {
	m := newMachine(t)
	m.notInstalled()
	saved := update.PublicKey
	update.PublicKey = m.r.keys.public
	t.Cleanup(func() { update.PublicKey = saved })
	cmd := update.Command(m.implementations(t))
	var out bytes.Buffer
	cmd.SetOut(&out)
	cmd.SetArgs([]string{"--check", "--feed", feedURL})
	cmd.SetContext(t.Context())

	require.NoError(t, cmd.Execute())

	assert.Contains(t, out.String(), "hubloo 1.5.0 is available, this is dev")
}
