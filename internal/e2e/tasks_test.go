package e2e_test

import (
	"io"
	"net/http"
	"os"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"google.golang.org/protobuf/encoding/protojson"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

func TestTheTasksReachTheStreamAndOutliveARestart(t *testing.T) {
	h := newHarness(t)
	h.start()
	s, _ := h.dial()
	s.subscribe(0)
	space := &hubloov1.CreateSpaceResponse{}
	h.call(http.MethodPost, "/v1/spaces", &hubloov1.CreateSpaceRequest{Name: "Home"}, space)
	made := &hubloov1.CreateTaskResponse{}
	h.call(http.MethodPost, "/v1/tasks", &hubloov1.CreateTaskRequest{SpaceId: space.GetSpace().GetId(), Title: "Task"}, made)
	taskID := made.GetTask().GetId()

	s.until(func(f *hubloov1.ServerFrame) bool { return f.GetEvent().GetTaskChanged().GetTaskId() == taskID })
	req, err := http.NewRequestWithContext(t.Context(), http.MethodPost,
		"http://hubloo/v1/tasks/"+taskID+"/artefacts/file?name=notes.md", strings.NewReader("# Notes"))
	require.NoError(t, err)
	resp, err := h.client().Do(req)
	require.NoError(t, err)
	defer func() { _ = resp.Body.Close() }()
	body, err := io.ReadAll(resp.Body)
	require.NoError(t, err)
	require.Equal(t, http.StatusOK, resp.StatusCode, string(body))
	var added hubloov1.Artefact
	require.NoError(t, protojson.Unmarshal(body, &added))

	h.stop()
	h.start()

	page := &hubloov1.GetTaskResponse{}
	h.call(http.MethodGet, "/v1/tasks/"+taskID, nil, page)
	assert.Equal(t, "Task", page.GetTask().GetTitle())
	require.Len(t, page.GetArtefacts(), 1)
	assert.Equal(t, added.GetPath(), page.GetArtefacts()[0].GetPath())
	content, err := os.ReadFile(page.GetArtefacts()[0].GetPath())
	require.NoError(t, err)
	assert.Equal(t, "# Notes", string(content))
	h.call(http.MethodDelete, "/v1/spaces/"+space.GetSpace().GetId(), nil, &hubloov1.DeleteSpaceResponse{})
	assert.NoFileExists(t, added.GetPath())
}
