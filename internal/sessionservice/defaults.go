package sessionservice

import (
	"context"

	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// A session that names no model or no effort keeps naming none: its agent follows the settings of
// its machine, which name the model as written there, such as opus[1m], with its context window.
// The service never writes what an agent resolves into a session; it only tells it, for display.

// learnRunning asks the agent of a session that names no model or no effort which ones it runs
// with, in the background once it started, for the menu of the models to tell them.
func (s *service) learnRunning(lr *liveRun) {
	lister, ok := lr.run.(executor.ModelLister)
	if !ok {
		return
	}
	s.mu.Lock()
	if s.closing {
		s.mu.Unlock()
		return
	}
	s.refreshes.Add(1)
	s.mu.Unlock()
	go func() {
		defer s.refreshes.Done()
		askCtx, cancel := context.WithTimeout(s.backgroundCtx, menuRefreshTimeout)
		defer cancel()
		models, err := lister.Models(askCtx)
		if err != nil {
			lr.log.Debug().Err(err).Msg("ask the agent the model and the effort it runs with")
			return
		}
		lr.keepRunning(models)
	}()
}

// keepRunning keeps the model and the effort the agent says it runs with in its menu of the
// models: an agent given no model tells its own as the default.
func (lr *liveRun) keepRunning(models *hubloov1.ListModelsResponse) {
	if model := models.GetDefaultModel(); model != "" {
		lr.model.Store(&model)
	}
	if effort := models.GetRunningEffort(); effort != "" {
		lr.effort.Store(&effort)
	}
}

// shownModels is the menu of the models kept as a session is shown it: the defaults of its machine
// only while fresh, since a menu kept long ago, or before the service started again, may tell
// settings since changed; and, when its agent runs, the model and the effort it says it runs with
// where the session names none, however old the menu.
func shownModels(models *hubloov1.ListModelsResponse, fresh bool, lr *liveRun, sess *hubloov1.Session) *hubloov1.ListModelsResponse {
	if !fresh {
		models.DefaultModel, models.DefaultEffort = "", ""
	}
	if lr != nil && sess.GetSettings().GetModel() == "" {
		if model := lr.model.Load(); model != nil {
			models.DefaultModel = *model
		}
	}
	models.RunningEffort = ""
	if lr != nil && sess.GetSettings().GetEffort() == "" {
		if effort := lr.effort.Load(); effort != nil {
			models.RunningEffort = *effort
		}
	}
	return models
}
