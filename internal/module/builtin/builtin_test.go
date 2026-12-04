package builtin_test

import (
	"context"
	"errors"
	"math"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"
	"google.golang.org/protobuf/encoding/prototext"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/machine"
	machinemocks "github.com/hubloo/hubloo/internal/machine/mocks"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/builtin"
	"github.com/hubloo/hubloo/internal/module/view"
)

var (
	now     = time.Date(2026, 11, 30, 10, 0, 0, 0, time.UTC)
	errDisk = errors.New("disk")
)

// source answers every reader with what the test sets, or err.
type source struct {
	usage      module.Usage
	limits     module.Limits
	agents     []module.Agent
	tasks      []module.Task
	background []module.BackgroundTask
	git        module.GitState
	pr         *module.PullRequest
	checks     module.Checks
	worksite   module.Worksite
	err        error
	// discards counts the worksites discarded; discardErr fails them.
	discards   int
	discardErr error
}

func (s *source) Usage(context.Context, string) (module.Usage, error)    { return s.usage, s.err }
func (s *source) Limits(context.Context, string) (module.Limits, error)  { return s.limits, s.err }
func (s *source) Agents(context.Context, string) ([]module.Agent, error) { return s.agents, s.err }
func (s *source) Tasks(context.Context, string) ([]module.Task, error)   { return s.tasks, s.err }
func (s *source) Git(context.Context, string) (module.GitState, error)   { return s.git, s.err }
func (s *source) Checks(context.Context, string) (module.Checks, error)  { return s.checks, s.err }
func (s *source) PullRequest(context.Context, string) (*module.PullRequest, error) {
	return s.pr, s.err
}

func (s *source) BackgroundTasks(context.Context, string) ([]module.BackgroundTask, error) {
	return s.background, s.err
}

func (s *source) Worksite(context.Context, string) (module.Worksite, error) { return s.worksite, s.err }

func (s *source) Discard(context.Context, string) error {
	s.discards++
	return s.discardErr
}

var everything = []module.Capability{
	module.CapabilityContext, module.CapabilityLimits, module.CapabilityAgents, module.CapabilityTasks,
	module.CapabilityBackgroundTasks, module.CapabilityGit, module.CapabilityPullRequests, module.CapabilityChecks,
	module.CapabilityWorksite,
}

func input(s *source) module.Input {
	return module.Input{
		SessionID: "ses_1", Now: now, Capabilities: everything,
		Usage: s, Limits: s, Agents: s, Tasks: s, BackgroundTasks: s, Git: s, PullRequests: s, Checks: s,
		Worksite: s,
	}
}

type viewCase struct {
	name   string
	source *source
	want   *hubloov1.View
}

func assertView(t *testing.T, want, got *hubloov1.View) {
	t.Helper()
	assert.Equal(t, prototext.Format(want), prototext.Format(got))
	assert.Equal(t, want == nil, got == nil)
}

func runCases(t *testing.T, b module.Block, cases []viewCase) {
	t.Helper()
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got, err := b.Compute(t.Context(), input(tc.source))
			require.NoError(t, err)
			assertView(t, tc.want, got)
		})
	}
	t.Run("a source that fails", func(t *testing.T) {
		_, err := b.Compute(t.Context(), input(&source{err: errDisk}))
		require.ErrorIs(t, err, errDisk)
	})
	t.Run("no source", func(t *testing.T) {
		got, err := b.Compute(t.Context(), module.Input{SessionID: "ses_1", Now: now, Capabilities: everything})
		require.NoError(t, err)
		assert.Nil(t, got)
	})
}

func row(r *hubloov1.Row) *hubloov1.View { return view.Row(r) }

// bar is a thin bar whose percentage the app writes.
func bar(label string, fraction float64) *hubloov1.View {
	return view.ProgressRow(&hubloov1.ProgressRow{Label: label, Fraction: fraction})
}

func TestContext(t *testing.T) {
	runCases(t, builtin.NewContext(), []viewCase{
		{"nothing yet", &source{}, nil},
		{"the bar", &source{usage: module.Usage{ContextFraction: 0.42}}, bar("Contexte", 0.42)},
		{"a full context", &source{usage: module.Usage{ContextFraction: 1.3}}, bar("Contexte", 1)},
	})
}

func machines(t *testing.T, name string, err error) *machinemocks.MachineService {
	t.Helper()
	m := machinemocks.NewMachineService(t)
	m.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Name: name}, err).Once()
	return m
}

func TestMachine(t *testing.T) {
	b := builtin.NewMachine(machines(t, "MacBook Pro de Maxime", nil))
	assert.Empty(t, b.Requires(), "every session of the service runs on its machine")

	got, err := b.Compute(t.Context(), module.Input{SessionID: "ses_1", Now: now})
	require.NoError(t, err)
	assertView(t, view.Section("Machine", "",
		row(&hubloov1.Row{Symbol: view.SymbolMachine, Text: "MacBook Pro de Maxime"})), got)

	// The name is read once: the mock answers a single call.
	again, err := b.Compute(t.Context(), module.Input{SessionID: "ses_2", Now: now})
	require.NoError(t, err)
	assertView(t, got, again)
}

func TestMachineWithoutANameShowsNothingAndReadsItAgain(t *testing.T) {
	m := machinemocks.NewMachineService(t)
	m.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Name: "  "}, nil).Once()
	m.EXPECT().Get(mock.Anything).Return(nil, errDisk).Once()
	m.EXPECT().Get(mock.Anything).Return(&hubloov1.Machine{Name: " Studio "}, nil).Once()
	b := builtin.NewMachine(m)

	blank, err := b.Compute(t.Context(), module.Input{SessionID: "ses_1", Now: now})
	require.NoError(t, err)
	assert.Nil(t, blank)

	_, err = b.Compute(t.Context(), module.Input{SessionID: "ses_1", Now: now})
	require.ErrorIs(t, err, errDisk)

	named, err := b.Compute(t.Context(), module.Input{SessionID: "ses_1", Now: now})
	require.NoError(t, err)
	assertView(t, view.Section("Machine", "", row(&hubloov1.Row{Symbol: view.SymbolMachine, Text: "Studio"})), named)
}

func TestLimits(t *testing.T) {
	// A Monday at 9 h on the machine, reported in UTC as the executors do.
	reset := time.Date(2026, 12, 7, 9, 0, 0, 0, time.Local).UTC()
	many := make([]module.Limit, 0, 6)
	rows := make([]*hubloov1.View, 0, 6)
	for _, name := range []string{"Semaine", "Fable", "Opus", "Sonnet", "Haiku", "Session"} {
		many = append(many, module.Limit{Name: name, Fraction: 0.5})
		rows = append(rows, bar(name, 0.5))
	}
	runCases(t, builtin.NewLimits(), []viewCase{
		{"no subscription", &source{}, nil},
		{"the limits as given", &source{limits: module.Limits{Reset: reset, Items: []module.Limit{
			{Name: "Semaine", Fraction: 0.38}, {Name: "Fable", Fraction: 0.714}, {Name: "Sonnet", Fraction: -0.1}, {Name: "Haiku", Fraction: math.NaN()},
		}}}, view.Section("Limites", "reset lun. 9 h",
			bar("Semaine", 0.38),
			bar("Fable", 0.714),
			bar("Sonnet", 0),
			bar("Haiku", 0),
		)},
		{"a reset at half past", &source{limits: module.Limits{
			Reset: time.Date(2026, 12, 6, 14, 30, 0, 0, time.Local), Items: many[:1],
		}}, view.Section("Limites", "reset dim. 14 h 30", rows[0])},
		{
			"more than five fold", &source{limits: module.Limits{Items: many}},
			view.Section("Limites", "", view.CollapsibleList(5, "voir plus", rows...)),
		},
		{"a limit near or reached is colored", &source{limits: module.Limits{Items: []module.Limit{
			{Name: "Session", Fraction: 0.81, Level: module.LimitNear},
			{Name: "Opus", Fraction: 1, Level: module.LimitReached},
		}}}, view.Section("Limites", "",
			view.ProgressRow(&hubloov1.ProgressRow{Label: "Session", Fraction: 0.81, Tone: hubloov1.Tone_TONE_WARNING}),
			view.ProgressRow(&hubloov1.ProgressRow{Label: "Opus", Fraction: 1, Tone: hubloov1.Tone_TONE_DANGER}),
		)},
	})
}

func TestAgents(t *testing.T) {
	runCases(t, builtin.NewAgents(), []viewCase{
		{"no agent", &source{}, nil},
		{"every agent done", &source{agents: []module.Agent{{Name: "Doc", Status: module.AgentSucceeded, Duration: time.Second}}}, nil},
		{"while one runs", &source{agents: []module.Agent{
			{Name: "Sécurité", Status: module.AgentRunning, Duration: 72 * time.Second},
			{Name: "Perf", Status: module.AgentRunning, Duration: 2 * time.Minute},
			{Name: "Doc", Status: module.AgentSucceeded, Duration: 22 * time.Second},
			{Name: "Tests", Status: module.AgentFailed},
			{Name: "Unknown"},
			{Name: "Long", Status: module.AgentRunning, Duration: 90 * time.Minute},
		}}, view.Section("Agents", "",
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "Sécurité", TrailingValue: "1 min"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "Perf", TrailingValue: "2 min"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_SUCCEEDED, Text: "Doc"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_FAILED, Text: "Tests"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "Long", TrailingValue: "1 h 30"}),
		)},
	})
}

func TestBackground(t *testing.T) {
	started := now.Add(-3 * time.Minute)
	script := "cat > notes.md <<EOF\nhello\nEOF"
	long := "pnpm exec vitest " + strings.Repeat("--reporter=dot ", 20)
	runCases(t, builtin.NewBackground(), []viewCase{
		{"no task", &source{}, nil},
		{"every task ended", &source{background: []module.BackgroundTask{
			{Command: "make lint", Shell: true, Status: module.BackgroundTaskSucceeded, Duration: time.Minute},
		}}, nil},
		{"while one runs", &source{background: []module.BackgroundTask{
			{Command: "npm run dev", Shell: true, Status: module.BackgroundTaskRunning, Started: started, Duration: 3 * time.Minute},
			{Command: "go test ./...", Shell: true, Status: module.BackgroundTaskFailed, Duration: 2 * time.Minute},
			{Command: "make lint", Shell: true, Status: module.BackgroundTaskSucceeded, Duration: 20 * time.Second},
			{Command: "tail -f log", Shell: true, Status: module.BackgroundTaskStopped},
			{Command: "Watch the deploy", Status: module.BackgroundTaskRunning, Duration: 90 * time.Minute},
			{Command: "ended without a word", Shell: true},
			{Command: "  \n ", Shell: true, Status: module.BackgroundTaskRunning},
		}}, view.Section("Arrière-plan", "",
			row(&hubloov1.Row{
				Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "npm run dev", Mono: true, TrailingValue: "3 min",
				TrailingSince: timestamppb.New(started),
			}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_FAILED, Text: "go test ./...", Mono: true, TrailingValue: "2 min"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_SUCCEEDED, Text: "make lint", Mono: true}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_CANCELLED, Text: "tail -f log", Mono: true}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "Watch the deploy", TrailingValue: "1 h 30"}),
		)},
		{"a command cut short keeps its whole text in its tooltip", &source{background: []module.BackgroundTask{
			{Command: script, Shell: true, Status: module.BackgroundTaskRunning},
			{Command: "  make   watch\t-j4 ", Shell: true, Status: module.BackgroundTaskRunning},
			{Command: long, Shell: true, Status: module.BackgroundTaskRunning},
		}}, view.Section("Arrière-plan", "",
			row(&hubloov1.Row{
				Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "cat > notes.md <<EOF", Mono: true, Tooltip: script,
			}),
			row(&hubloov1.Row{
				Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "make watch -j4", Mono: true, Tooltip: "make   watch\t-j4",
			}),
			row(&hubloov1.Row{
				Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: strings.TrimSpace(long)[:200] + "…", Mono: true,
				Tooltip: strings.TrimSpace(long),
			}),
		)},
		{"a script longer than its tooltip", &source{background: []module.BackgroundTask{
			{Command: "echo start\n" + strings.Repeat("é", 1200), Shell: true, Status: module.BackgroundTaskRunning},
		}}, view.Section("Arrière-plan", "",
			row(&hubloov1.Row{
				Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "echo start", Mono: true,
				Tooltip: "echo start\n" + strings.Repeat("é", 989) + "…",
			}),
		)},
		{"only tasks without words", &source{background: []module.BackgroundTask{
			{Status: module.BackgroundTaskRunning},
		}}, nil},
	})
}

func TestTasks(t *testing.T) {
	runCases(t, builtin.NewTasks(), []viewCase{
		{"no task", &source{}, nil},
		{"only unknown tasks", &source{tasks: []module.Task{{Text: "?"}}}, nil},
		{"the tasks in their order", &source{tasks: []module.Task{
			{Text: "Lire l'auth actuelle", Status: module.TaskDone},
			{Text: "Lancer les tests", Status: module.TaskActive},
			{Text: "Nettoyer les routes", Status: module.TaskPending},
			{Text: "Unknown"},
		}}, view.Section("Tâches", "",
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_TASK_DONE, Text: "Lire l'auth actuelle", Muted: true}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_TASK_ACTIVE, Text: "Lancer les tests"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_TASK_PENDING, Text: "Nettoyer les routes"}),
		)},
	})
}

func TestGit(t *testing.T) {
	branch := row(&hubloov1.Row{Symbol: "arrow.triangle.branch", Text: "feat/auth-middleware", Mono: true, TrailingValue: "↑3"})
	pr := func(state module.PullRequestState) *source {
		return &source{pr: &module.PullRequest{Number: 142, Title: "Auth en middleware", State: state, URL: "https://github.com/hubloo/api/pull/142"}}
	}
	prRow := func(symbol string, tone hubloov1.Tone) *hubloov1.View {
		return view.Section("Git", "", row(&hubloov1.Row{
			Symbol: symbol, SymbolTone: tone, Text: "Auth en middleware", TrailingValue: "#142",
			Link: "https://github.com/hubloo/api/pull/142",
		}))
	}
	runCases(t, builtin.NewGit(), []viewCase{
		{"nothing to show", &source{}, nil},
		{"a worktree", &source{
			git: module.GitState{Branch: "feat/auth-middleware", Ahead: 3, Worktree: "auth", ProjectFolder: "api", Added: 48, Removed: 24},
			pr:  &module.PullRequest{Number: 142, Title: "Auth en middleware", State: module.PullRequestOpen, URL: "https://github.com/hubloo/api/pull/142"},
		}, view.Section("Git", "",
			branch,
			row(&hubloov1.Row{Symbol: "folder.badge.gearshape", Text: "auth", Mono: true, TrailingDiff: &hubloov1.DiffStats{Added: 48, Removed: 24}}),
			row(&hubloov1.Row{
				Symbol: "arrow.triangle.pull", SymbolTone: hubloov1.Tone_TONE_SUCCESS, Text: "Auth en middleware",
				TrailingValue: "#142", Link: "https://github.com/hubloo/api/pull/142",
			}),
		)},
		{
			"the folder of the project, clean, pushed", &source{git: module.GitState{Branch: "main", ProjectFolder: "api"}},
			view.Section("Git", "",
				row(&hubloov1.Row{Symbol: "arrow.triangle.branch", Text: "main", Mono: true}),
				row(&hubloov1.Row{Symbol: "folder", Text: "api", Mono: true}),
			),
		},
		{"a draft", pr(module.PullRequestDraft), prRow("arrow.triangle.pull", hubloov1.Tone_TONE_SECONDARY)},
		{"merged", pr(module.PullRequestMerged), prRow("arrow.triangle.merge", hubloov1.Tone_TONE_MERGED)},
		{"closed", pr(module.PullRequestClosed), prRow("arrow.triangle.pull", hubloov1.Tone_TONE_DANGER)},
		{"unknown", pr(module.PullRequestUnknown), prRow("arrow.triangle.pull", hubloov1.Tone_TONE_UNSPECIFIED)},
	})
}

func TestGitWithoutPullRequests(t *testing.T) {
	s := &source{pr: &module.PullRequest{Number: 1, Title: "Hidden"}}
	in := input(s)
	in.Capabilities = []module.Capability{module.CapabilityGit}

	got, err := builtin.NewGit().Compute(t.Context(), in)

	require.NoError(t, err)
	assert.Nil(t, got, "the pull request needs a connector that knows it")
}

func TestGitWhenThePullRequestFails(t *testing.T) {
	in := input(&source{})
	in.PullRequests = &source{err: errDisk}

	_, err := builtin.NewGit().Compute(t.Context(), in)

	require.ErrorIs(t, err, errDisk)
}

func TestCI(t *testing.T) {
	check := func(name string, status module.CheckStatus, d time.Duration) module.Check {
		return module.Check{Name: name, Status: status, Duration: d, URL: "https://ci/" + name}
	}
	succeeded := func(n int) []module.Check {
		out := make([]module.Check, 0, n)
		for range n {
			out = append(out, check("ok", module.CheckSucceeded, time.Minute))
		}
		return out
	}
	runCases(t, builtin.NewCI(), []viewCase{
		{"no check", &source{}, nil},
		{"only skipped", &source{checks: module.Checks{Provider: "GitHub Actions", Items: []module.Check{check("lint", module.CheckSkipped, 0)}}}, nil},
		{"failures, then running, then the successes", &source{checks: module.Checks{
			Provider: "GitHub Actions", URL: "https://ci/runs/1",
			Items: append([]module.Check{
				check("build", module.CheckRunning, time.Minute),
				check("e2e", module.CheckFailed, 2*time.Minute),
			}, succeeded(6)...),
		}}, view.LinkedSection("GitHub Actions", "", "https://ci/runs/1",
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_FAILED, Text: "e2e", TrailingValue: "2 min", Link: "https://ci/e2e"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "build", TrailingValue: "1 min", Link: "https://ci/build"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_SUCCEEDED, Text: "6 vérifications réussies"}),
		)},
		{
			"one success, no provider", &source{checks: module.Checks{Items: succeeded(1)}},
			view.Section("CI", "", row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_SUCCEEDED, Text: "1 vérification réussie"})),
		},
		{"more than five rows fold", &source{checks: module.Checks{Provider: "GitHub Actions", Items: append([]module.Check{
			check("q", module.CheckPending, 0),
			check("a", module.CheckFailed, 0),
			check("b", module.CheckCancelled, 0),
			check("c", module.CheckFailed, 0),
			check("d", module.CheckRunning, 0),
			check("s", module.CheckSkipped, 0),
			check("u", module.CheckUnknown, 0),
		}, succeeded(2)...)}}, view.Section("GitHub Actions", "", view.CollapsibleList(5, "voir plus",
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_FAILED, Text: "a", Link: "https://ci/a"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_FAILED, Text: "c", Link: "https://ci/c"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_CANCELLED, Text: "b", Link: "https://ci/b"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_RUNNING, Text: "d", Link: "https://ci/d"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_PENDING, Text: "q", Link: "https://ci/q"}),
			row(&hubloov1.Row{Status: hubloov1.StatusKind_STATUS_KIND_SUCCEEDED, Text: "2 vérifications réussies"}),
		))},
	})
}

func TestCommits(t *testing.T) {
	commit := func(hash, subject string, ago time.Duration) module.Commit {
		return module.Commit{Hash: hash, Subject: subject, Time: now.Add(-ago)}
	}
	three := []module.Commit{
		commit("c9d81aa5f0", "Add auth tests", 2*time.Minute),
		commit("7be03d1", "Use middleware on user routes", 3*time.Hour),
		commit("a41f", "Add auth middleware", 50*time.Hour),
	}
	threeRows := []*hubloov1.View{
		row(&hubloov1.Row{Code: "c9d81aa", Text: "Add auth tests", TrailingValue: "2m"}),
		row(&hubloov1.Row{Code: "7be03d1", Text: "Use middleware on user routes", TrailingValue: "3h"}),
		row(&hubloov1.Row{Code: "a41f", Text: "Add auth middleware", TrailingValue: "2j"}),
	}
	more := append(append([]module.Commit(nil), three...),
		commit("1111111", "Older", 60*time.Hour),
		module.Commit{Hash: "2222222", Subject: "Oldest"},
		commit("3333333", "Just now", 10*time.Second),
	)
	moreRows := append(append([]*hubloov1.View(nil), threeRows...),
		row(&hubloov1.Row{Code: "1111111", Text: "Older", TrailingValue: "2j"}),
		row(&hubloov1.Row{Code: "2222222", Text: "Oldest"}),
		row(&hubloov1.Row{Code: "3333333", Text: "Just now", TrailingValue: "1m"}),
	)
	runCases(t, builtin.NewCommits(), []viewCase{
		{"no commit", &source{}, nil},
		{"three commits", &source{git: module.GitState{Commits: three}}, view.Section("Commits", "", threeRows...)},
		{
			"the others fold", &source{git: module.GitState{Commits: more}},
			view.Section("Commits", "", view.CollapsibleList(3, "3 de plus", moreRows...)),
		},
		{
			"the fold counts the whole branch", &source{git: module.GitState{Commits: more, CommitCount: 45}},
			view.Section("Commits", "", view.CollapsibleList(3, "42 de plus", moreRows...)),
		},
		{
			"a truncated count is a lower bound",
			&source{git: module.GitState{Commits: more, CommitCount: 500, CommitCountTruncated: true}},
			view.Section("Commits", "", view.CollapsibleList(3, "plus de 497", moreRows...)),
		},
		{
			"a count below the commits held is ignored", &source{git: module.GitState{Commits: more, CommitCount: 2}},
			view.Section("Commits", "", view.CollapsibleList(3, "3 de plus", moreRows...)),
		},
	})
}

func TestTheBlocksAreDistinctAndRequireCapabilities(t *testing.T) {
	var registry module.Registry
	app := fxtest.New(t, module.Module, builtin.Module,
		fx.Supply(fx.Annotate(machinemocks.NewMachineService(t), fx.As(new(machine.MachineService)))),
		fx.Populate(&registry))
	app.RequireStart()
	defer app.RequireStop()

	var ids []string
	for _, b := range registry.Blocks() {
		ids = append(ids, b.ID())
		// The machine is the one block every session has.
		if b.ID() != "machine" {
			assert.NotEmpty(t, b.Requires(), b.ID())
		}
	}
	assert.Equal(t, []string{
		"context", "limits", "machine", "agents", "background", "tasks", "git", "worksite", "ci", "commits",
	}, ids)
}
