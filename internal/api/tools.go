package api

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"

	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/tool"
)

// toolsTimeout bounds the look at the tools: looking for a tool may start its service, which takes
// seconds, and a tool that does not answer in time is listed with its problem.
const toolsTimeout = 10 * time.Second

// maxJoinBody bounds the body of a join: a code sealed for the service is far smaller.
const maxJoinBody = 64 << 10

// handleListTools answers the tools installed on the machine, by name. It serves any user
// identified: the tools are the machine's, shared by everyone it serves, but a tool that is per
// user answers for the user of the request. Neither the path of a tool nor the reason it is not used
// leaves the service: they may name folders of the user.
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

// handleJoinTool joins the user of the request to the server of a tool that is per user, with the
// pairing code its server printed, and answers the tool as the user now sees it. The code is a
// secret: neither the request nor the error of the tool is logged, and no answer quotes it.
func handleJoinTool(tools tool.Tools, enc encoder) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		userID, err := identity.UserFrom(r.Context())
		if err != nil {
			enc.unauthenticated(w, r)
			return
		}
		name := r.PathValue("name")
		var req hubloov1.JoinToolRequest
		if err := decodeJoin(r, &req); err != nil || req.GetName() != "" && req.GetName() != name {
			enc.error(w, r, http.StatusBadRequest, "INVALID_ARGUMENT", "the body is not a JoinToolRequest for this tool")
			return
		}
		status, err := tools.Join(r.Context(), tool.JoinRequest{
			Name: name, UserID: userID, SealedCode: req.GetSealedCode(), Code: req.GetCode(),
		})
		if refused, ok := errors.AsType[*tool.RefusedError](err); ok {
			enc.error(w, r, http.StatusBadRequest, refused.Code, "the tool, or its server, refuses the code")
			return
		}
		if problem, ok := errors.AsType[*tool.MachineError](err); ok {
			enc.error(w, r, http.StatusConflict, problem.Code, "a problem of the machine keeps the tool from joining")
			return
		}
		switch {
		case errors.Is(err, tool.ErrNotFound):
			enc.error(w, r, http.StatusNotFound, tool.ErrNotFound.Error(), "no tool per user goes by this name")
		case errors.Is(err, tool.ErrInvalidArgument):
			enc.error(w, r, http.StatusBadRequest, tool.ErrInvalidArgument.Error(), "the code cannot be read")
		case errors.Is(err, tool.ErrNotInstalled):
			enc.error(w, r, http.StatusConflict, tool.ErrNotInstalled.Error(), "the tool is not installed on the machine")
		case errors.Is(err, tool.ErrOutdated):
			enc.error(w, r, http.StatusConflict, tool.ErrOutdated.Error(), "the tool is too old to join: update it")
		case errors.Is(err, tool.ErrIncompatible):
			enc.error(w, r, http.StatusConflict, tool.ErrIncompatible.Error(), "the tool and its server speak no common API")
		case errors.Is(err, tool.ErrUnreachable):
			enc.error(w, r, http.StatusServiceUnavailable, tool.ErrUnreachable.Error(), "the server of the tool does not answer")
		case err != nil:
			enc.failure(w, r, err, "join a tool")
		default:
			enc.message(w, r, http.StatusOK, &hubloov1.JoinToolResponse{Tool: toolMessage(status)})
		}
	}
}

// decodeJoin reads a JoinToolRequest, in protobuf when the request says so and in JSON otherwise,
// ignoring the fields a newer app sends.
func decodeJoin(r *http.Request, req *hubloov1.JoinToolRequest) error {
	body, err := io.ReadAll(io.LimitReader(r.Body, maxJoinBody+1))
	switch {
	case err != nil:
		return err //nolint:wrapcheck // the caller answers any failure the same
	case len(body) > maxJoinBody:
		return errors.New("the body is too large")
	case len(body) == 0:
		return nil
	case strings.HasPrefix(r.Header.Get("Content-Type"), ContentTypeProtobuf):
		return proto.Unmarshal(body, req) //nolint:wrapcheck // idem
	}
	return unmarshalJSON.Unmarshal(body, req) //nolint:wrapcheck // idem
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
