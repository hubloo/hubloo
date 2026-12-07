package api

import (
	"context"
	"net/http"
	"time"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/tool"
)

// toolsTimeout bounds the look at the tools: looking for a tool may start its service, which takes
// seconds, and a tool that does not answer in time is listed with its problem.
const toolsTimeout = 10 * time.Second

// handleListTools answers the tools installed on the machine, by name. It serves any user
// identified: the tools are the machine's, shared by everyone it serves. Neither the path of a tool
// nor the reason it is not used leaves the service: they may name folders of the user.
func handleListTools(tools tool.Tools, enc encoder) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), toolsTimeout)
		statuses := tools.Statuses(ctx)
		cancel()
		resp := &hubloov1.ListToolsResponse{Tools: make([]*hubloov1.Tool, 0, len(statuses))}
		for _, status := range statuses {
			if !status.Installed {
				continue
			}
			resp.Tools = append(resp.Tools, toolMessage(status))
		}
		enc.message(w, r, http.StatusOK, resp)
	}
}

// toolMessage is the tool a status tells, as it leaves the service: neither its path nor its
// reason.
func toolMessage(status tool.Status) *hubloov1.Tool {
	message := &hubloov1.Tool{Name: status.Name, Title: status.Title, Version: status.Version, Problem: status.Problem}
	if status.Account != nil {
		message.Account = &hubloov1.ToolAccount{Server: status.Account.Server, Name: status.Account.Name}
	}
	return message
}
