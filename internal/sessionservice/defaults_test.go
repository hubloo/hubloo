package sessionservice_test

import (
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/sessionservice"
)

// opus1m is the model the settings of the machine of the tests name, opus[1m], as it resolves.
const opus1m = "claude-opus-5-5[1m]"

// withDefaults has the next agents given no model run opus1m, and those given no effort effort.
func (e *env) withDefaults(effort string) {
	e.exec.mu.Lock()
	defer e.exec.mu.Unlock()
	e.exec.defaultModel, e.exec.defaultEffort = opus1m, effort
}

// createNaming creates a session with the given model and effort, and waits for its run.
func (e *env) createNaming(t *testing.T, clientMessageID, model, effort string) *hubloov1.Session {
	t.Helper()
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: clientMessageID,
		Settings: &hubloov1.SessionSettings{Model: model, Effort: effort},
	})
	require.NoError(t, err)
	e.exec.next(t)
	return s
}

func listModels(t *testing.T, e *env, sessionID string) *hubloov1.ListModelsResponse {
	t.Helper()
	models, err := e.service.ListModels(t.Context(), e.owner, &hubloov1.ListModelsRequest{SessionId: sessionID})
	require.NoError(t, err)
	return models
}

func TestTheMenuOfTheModelsTellsTheDefaultsOfTheMachine(t *testing.T) {
	e := newEnv(t)
	e.withDefaults("medium")
	s := stopped(t, e, waiting)

	models := listModels(t, e, s.GetId())

	assert.Equal(t, opus1m, models.GetDefaultModel())
	assert.Equal(t, "medium", models.GetDefaultEffort())
	probe := e.exec.spec(e.exec.count() - 1)
	assert.Empty(t, probe.Settings.GetModel(), "the agent aside runs the defaults, whatever the session names")
	assert.Empty(t, probe.Settings.GetEffort())
}

func TestASessionThatNamesNoneKeepsNamingNone(t *testing.T) {
	e := newEnv(t)
	e.withDefaults("medium")
	known := e.createNaming(t, "msg_known", "", "")
	require.NoError(t, e.service.Stop(t.Context(), e.owner, &hubloov1.StopSessionRequest{SessionId: known.GetId()}))
	listModels(t, e, known.GetId())
	e.exec.next(t)

	s := e.createNaming(t, "msg_unnamed", "", "")

	spec := e.exec.spec(e.exec.count() - 1)
	assert.Empty(t, spec.Settings.GetModel(), "the agent follows the settings of the machine, [1m] included")
	assert.Empty(t, spec.Settings.GetEffort())
	got, err := e.service.Get(t.Context(), e.owner, s.GetId())
	require.NoError(t, err)
	assert.Empty(t, got.GetSettings().GetModel(), "what the agent resolves is never written into the session")
	assert.Empty(t, got.GetSettings().GetEffort())
	assert.Equal(t, opus1m, listModels(t, e, s.GetId()).GetDefaultModel(), "it is only shown")
}

func TestTheMenuTellsTheEffortTheAgentOfASessionNamingAModelRuns(t *testing.T) {
	e := newEnv(t)
	e.withDefaults("high")
	s := e.createNaming(t, "msg_haiku", "haiku", "")

	require.Eventually(t, func() bool { return listModels(t, e, s.GetId()).GetRunningEffort() == "high" },
		waitFor, 5*time.Millisecond, "the agent tells the effort it runs once it started")
	models := listModels(t, e, s.GetId())
	assert.Empty(t, models.GetDefaultEffort(), "the default effort goes with the default model")
	named := e.createNaming(t, "msg_named", "haiku", "low")
	assert.Empty(t, listModels(t, e, named.GetId()).GetRunningEffort(), "a session that names its effort shows it")
}

func TestTheMenuTellsTheEffortOfTheModelTheAgentSwitchedTo(t *testing.T) {
	e := newEnv(t)
	e.withDefaults("xhigh")
	s, err := e.service.Create(t.Context(), e.owner, &hubloov1.CreateSessionRequest{
		Cwd: work, Text: "hello", ClientMessageId: "msg_switch", Settings: &hubloov1.SessionSettings{Model: "opus"},
	})
	require.NoError(t, err)
	run := e.exec.next(t)
	require.Eventually(t, func() bool { return listModels(t, e, s.GetId()).GetRunningEffort() == "xhigh" },
		waitFor, 5*time.Millisecond)
	run.mu.Lock()
	run.runningEffort = "medium"
	run.mu.Unlock()
	model := "sonnet"

	_, err = e.service.Update(t.Context(), e.owner, &hubloov1.UpdateSessionRequest{SessionId: s.GetId(), Model: &model})

	require.NoError(t, err)
	assert.Equal(t, "medium", listModels(t, e, s.GetId()).GetRunningEffort(),
		"the effort the model switched to applies, told as the change answers")
}

func TestStaleDefaultsAreNeverShown(t *testing.T) {
	e := newEnv(t)
	clock := newTestClock(t, e)
	e.withDefaults("medium")
	s := stopped(t, e, waiting)
	listModels(t, e, s.GetId())
	e.exec.next(t)
	gate := make(chan struct{})
	e.nextMenus("review", gate)
	clock.advance(sessionservice.MenuStaleAfter)

	models := listModels(t, e, s.GetId())

	assert.NotEmpty(t, models.GetModels(), "the models kept answer at once")
	assert.Empty(t, models.GetDefaultModel(), "defaults kept long ago may be wrong")
	assert.Empty(t, models.GetDefaultEffort())
	e.exec.next(t)
	close(gate)
	require.Eventually(t, func() bool { return listModels(t, e, s.GetId()).GetDefaultModel() != "" },
		waitFor, 5*time.Millisecond, "the refresh brings them back")
}

func TestALongRunningAgentKeepsShowingTheModelItRuns(t *testing.T) {
	e := newEnv(t)
	clock := newTestClock(t, e)
	e.withDefaults("medium")
	s := e.createNaming(t, "msg_unnamed", "", "")
	require.Eventually(t, func() bool { return listModels(t, e, s.GetId()).GetDefaultModel() == opus1m },
		waitFor, 5*time.Millisecond)

	clock.advance(2 * sessionservice.MenuStaleAfter)
	models := listModels(t, e, s.GetId())

	assert.Equal(t, opus1m, models.GetDefaultModel(), "the agent that runs tells its model, however old the menu")
	assert.Equal(t, "medium", models.GetRunningEffort())
	require.Eventually(t, func() bool {
		return listModels(t, e, s.GetId()).GetDefaultEffort() == "medium"
	}, waitFor, 5*time.Millisecond, "the refresh through the agent makes the menu fresh again")
}

func TestAnAgentRunningAModelOfItsOwnNeverKeepsTheDefaultsFresh(t *testing.T) {
	e := newEnv(t)
	clock := newTestClock(t, e)
	e.withDefaults("medium")
	stoppedSession := stopped(t, e, waiting)
	assert.Equal(t, opus1m, listModels(t, e, stoppedSession.GetId()).GetDefaultModel())
	e.exec.next(t)
	running := e.createNaming(t, "msg_haiku", "haiku", "")

	// The composer of the session that runs asks for its menus about once a minute.
	for range 16 {
		clock.advance(time.Minute)
		listModels(t, e, running.GetId())
	}
	gate := make(chan struct{})
	e.nextMenus("review", gate)
	e.withDefaults("medium")
	e.exec.mu.Lock()
	e.exec.defaultModel = "claude-sonnet-5-5"
	e.exec.mu.Unlock()
	models := listModels(t, e, stoppedSession.GetId())

	assert.Empty(t, models.GetDefaultModel(), "defaults told 16 minutes ago are not shown as fresh")
	e.exec.next(t)
	close(gate)
	require.Eventually(t, func() bool {
		return listModels(t, e, stoppedSession.GetId()).GetDefaultModel() == "claude-sonnet-5-5"
	}, waitFor, 5*time.Millisecond, "an agent aside tells the default the settings of the machine name now")
}
