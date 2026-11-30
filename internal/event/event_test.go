package event_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/event"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

func TestSessionIDNamesTheSessionOfTheChange(t *testing.T) {
	assert.Equal(t, "ses_1", event.SessionID(&hubloov1.Event{
		Change: &hubloov1.Event_Session{Session: &hubloov1.Session{Id: "ses_1"}},
	}))
	assert.Equal(t, "ses_2", event.SessionID(&hubloov1.Event{
		Change: &hubloov1.Event_Item{Item: &hubloov1.Item{Id: "itm_1", SessionId: "ses_2"}},
	}))
	assert.Equal(t, "ses_3", event.SessionID(&hubloov1.Event{
		Change: &hubloov1.Event_Git{Git: &hubloov1.GitState{SessionId: "ses_3"}},
	}))
	assert.Equal(t, "ses_4", event.SessionID(&hubloov1.Event{
		Change: &hubloov1.Event_Module{Module: &hubloov1.ModuleState{ModuleId: "git", SessionId: "ses_4"}},
	}))
	assert.Empty(t, event.SessionID(&hubloov1.Event{
		Change: &hubloov1.Event_Project{Project: &hubloov1.Project{Id: "prj_1"}},
	}))
	assert.Empty(t, event.SessionID(&hubloov1.Event{}))
}
