package api

import (
	"cmp"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"unicode/utf8"

	"google.golang.org/protobuf/encoding/protojson"
	"google.golang.org/protobuf/proto"

	"github.com/hubloo/hubloo/internal/attachment"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/executor"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/inspector"
	"github.com/hubloo/hubloo/internal/item"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/session"
	"github.com/hubloo/hubloo/internal/sessionservice"
	"github.com/hubloo/hubloo/internal/task"
	"github.com/hubloo/hubloo/internal/user"
)

// maxBody bounds the body of a request: settings, a command or a text fit well within.
const maxBody = 4 << 20

// maxMessageBody bounds the body of a request that carries a message of the user: its images,
// 15 MB at most, fit within in JSON, which writes them in base64.
const maxMessageBody = 24 << 20

var unmarshalJSON = protojson.UnmarshalOptions{DiscardUnknown: true}

// sessionRoutes serves the routes of the SessionService, and the blocks and the actions of the
// modules. The sessions it answers say whether another process still writes their conversation,
// which only the import of the history knows.
type sessionRoutes struct {
	enc       encoder
	identity  identity.Identity
	sessions  sessionservice.SessionService
	modules   module.Runner
	inspector inspector.Inspector
	imports   importer.Service
}

// handlers returns the handler of each route this file serves, by pattern.
func (s sessionRoutes) handlers() map[string]http.HandlerFunc {
	return map[string]http.HandlerFunc{
		"POST /v1/sessions": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.CreateSessionRequest{}
			if err := s.decodeWithin(r, req, maxMessageBody); err != nil {
				return nil, err
			}
			created, err := s.sessions.Create(r.Context(), userID, req)
			return &hubloov1.CreateSessionResponse{Session: created}, err
		}),
		"GET /v1/sessions": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			query := r.URL.Query()
			size, err := intParam(query.Get("page_size"))
			if err != nil {
				return nil, err
			}
			listed, err := s.sessions.List(r.Context(), userID, &hubloov1.ListSessionsRequest{
				IncludeArchived: query.Get("include_archived") == "true",
				PageSize:        int32(size), //nolint:gosec // bounded by intParam
				PageToken:       query.Get("page_token"),
			})
			if err != nil {
				return nil, err
			}
			return listed, s.imports.MarkLive(r.Context(), userID, listed.GetSessions()...)
		}),
		"GET /v1/sessions/{session_id}": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			got, err := s.sessions.Get(r.Context(), userID, r.PathValue("session_id"))
			if err != nil {
				return nil, err
			}
			return &hubloov1.GetSessionResponse{Session: got}, s.imports.MarkLive(r.Context(), userID, got)
		}),
		"PATCH /v1/sessions/{session_id}": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.UpdateSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return s.sessions.Update(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/messages": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.SendMessageRequest{}
			if err := s.decodeWithin(r, req, maxMessageBody); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return &hubloov1.SendMessageResponse{}, s.sessions.Send(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/messages/{client_message_id}/withdraw": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.WithdrawMessageRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId, req.ClientMessageId = r.PathValue("session_id"), r.PathValue("client_message_id")
			withdrawn, err := s.sessions.Withdraw(r.Context(), userID, req)
			return &hubloov1.WithdrawMessageResponse{Withdrawn: withdrawn}, err
		}),
		"POST /v1/sessions/{session_id}/messages/{client_message_id}/send-now": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.SendMessageNowRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId, req.ClientMessageId = r.PathValue("session_id"), r.PathValue("client_message_id")
			sent, err := s.sessions.SendNow(r.Context(), userID, req)
			return &hubloov1.SendMessageNowResponse{Sent: sent}, err
		}),
		"POST /v1/sessions/{session_id}/interrupt": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.InterruptSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return &hubloov1.InterruptSessionResponse{}, s.sessions.Interrupt(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/permissions/{request_id}": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.AnswerPermissionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId, req.RequestId = r.PathValue("session_id"), r.PathValue("request_id")
			return &hubloov1.AnswerPermissionResponse{}, s.sessions.Answer(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/cards/{card_id}/answer": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.AnswerCardRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId, req.CardId = r.PathValue("session_id"), r.PathValue("card_id")
			return &hubloov1.AnswerCardResponse{}, s.sessions.AnswerCard(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/cards/{card_id}/actions/{action_id}": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.ActOnCardRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId, req.CardId, req.ActionId = r.PathValue("session_id"), r.PathValue("card_id"), r.PathValue("action_id")
			return &hubloov1.ActOnCardResponse{}, s.sessions.ActOnCard(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/read": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.MarkReadRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return &hubloov1.MarkReadResponse{}, s.sessions.MarkRead(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/archive": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.ArchiveSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return &hubloov1.ArchiveSessionResponse{}, s.sessions.Archive(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/unarchive": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.UnarchiveSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return &hubloov1.UnarchiveSessionResponse{}, s.sessions.Unarchive(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/stop": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.StopSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return &hubloov1.StopSessionResponse{}, s.sessions.Stop(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/complete": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.CompleteSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			completed, err := s.sessions.Complete(r.Context(), userID, req)
			return &hubloov1.CompleteSessionResponse{Session: completed}, err
		}),
		"POST /v1/sessions/{session_id}/duplicate": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.DuplicateSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			duplicated, err := s.sessions.Duplicate(r.Context(), userID, req)
			return &hubloov1.DuplicateSessionResponse{Session: duplicated}, err
		}),
		"POST /v1/sessions/{session_id}/delete": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.DeleteSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return &hubloov1.DeleteSessionResponse{}, s.sessions.Delete(r.Context(), userID, req)
		}),
		"GET /v1/sessions/{session_id}/items": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			query := r.URL.Query()
			before, err := strconv.ParseInt(cmp.Or(query.Get("before"), "0"), 10, 64)
			if err != nil {
				return nil, fmt.Errorf("%w: before is not a number", sessionservice.ErrInvalidArgument)
			}
			limit, err := intParam(query.Get("limit"))
			if err != nil {
				return nil, err
			}
			scope := agentScope(query.Get("agent_scope"))
			return s.sessions.ListItems(r.Context(), userID, &hubloov1.ListItemsRequest{
				SessionId: r.PathValue("session_id"), Before: before,
				Limit:      int32(limit), //nolint:gosec // bounded by intParam
				AgentScope: scope, AgentId: query.Get("agent_id"),
			})
		}),
		"GET /v1/sessions/{session_id}/modules": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			// The blocks are kept by session only: the session is first checked to be the user's.
			got, err := s.sessions.Get(r.Context(), userID, r.PathValue("session_id"))
			if err != nil {
				return nil, err
			}
			return &hubloov1.ListModulesResponse{Modules: s.modules.States(got.GetId())}, nil
		}),
		"POST /v1/sessions/{session_id}/modules/{module_id}/actions/{action_id}": s.serve(
			func(r *http.Request, userID string) (proto.Message, error) {
				got, err := s.sessions.Get(r.Context(), userID, r.PathValue("session_id"))
				if err != nil {
					return nil, err
				}
				err = s.inspector.Action(r.Context(), userID, got.GetId(), r.PathValue("module_id"), r.PathValue("action_id"))
				return &hubloov1.RunModuleActionResponse{}, err
			}),
		"POST /v1/sessions/{session_id}/view": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.ViewSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			got, err := s.sessions.Get(r.Context(), userID, r.PathValue("session_id"))
			if err != nil {
				return nil, err
			}
			s.inspector.View(got.GetId(), req.GetViewed())
			return &hubloov1.ViewSessionResponse{}, nil
		}),
		"GET /v1/sessions/{session_id}/models": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			return s.sessions.ListModels(r.Context(), userID, &hubloov1.ListModelsRequest{SessionId: r.PathValue("session_id")})
		}),
		"GET /v1/sessions/{session_id}/commands": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			return s.sessions.ListCommands(r.Context(), userID, &hubloov1.ListCommandsRequest{SessionId: r.PathValue("session_id")})
		}),
		"GET /v1/sessions/{session_id}/files": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			query := r.URL.Query()
			limit, err := intParam(query.Get("limit"))
			if err != nil {
				return nil, err
			}
			return s.sessions.SuggestFiles(r.Context(), userID, &hubloov1.SuggestFilesRequest{
				SessionId: r.PathValue("session_id"), Query: query.Get("query"),
				Limit: int32(limit), //nolint:gosec // bounded by intParam
			})
		}),
		"POST /v1/sessions/{session_id}/rewind": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.RewindSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return s.sessions.Rewind(r.Context(), userID, req)
		}),
		"POST /v1/sessions/{session_id}/fork": s.serve(func(r *http.Request, userID string) (proto.Message, error) {
			req := &hubloov1.ForkSessionRequest{}
			if err := s.decode(r, req); err != nil {
				return nil, err
			}
			req.SessionId = r.PathValue("session_id")
			return s.sessions.Fork(r.Context(), userID, req)
		}),
	}
}

// serve answers a route of a user: the message fn returns, or the error envelope of its error.
func (s sessionRoutes) serve(fn func(r *http.Request, userID string) (proto.Message, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		userID, err := s.identity.UserID(r)
		if err != nil {
			s.enc.log.Warn().Err(err).Msg("refuse a request")
			s.enc.error(w, r, http.StatusUnauthorized, "UNAUTHENTICATED", "no user for this request")
			return
		}
		msg, err := fn(r, userID)
		if err != nil {
			status, code, message := describe(err)
			switch {
			case status == http.StatusInternalServerError:
				s.enc.log.Error().Err(err).Str("route", r.Pattern).Msg("answer a request")
			case errors.Is(err, executor.ErrRefused):
				// What the agent refused is the user's to know, and a developer's to read in the logs.
				s.enc.log.Warn().Err(err).Str("route", r.Pattern).Msg("the agent refused a request")
			}
			s.enc.error(w, r, status, code, message)
			return
		}
		s.enc.message(w, r, http.StatusOK, msg)
	}
}

// decode reads the body of r into msg, in protobuf when it says so and in JSON otherwise; an empty
// body leaves msg empty.
func (s sessionRoutes) decode(r *http.Request, msg proto.Message) error {
	return s.decodeWithin(r, msg, maxBody)
}

// decodeWithin is decode for a body of at most limit bytes.
func (s sessionRoutes) decodeWithin(r *http.Request, msg proto.Message, limit int) error {
	return decodeBody(r, msg, limit, sessionservice.ErrInvalidArgument)
}

// decodeBody reads the body of r, of at most limit bytes, into msg, in protobuf when it says so and
// in JSON otherwise; an empty body leaves msg empty. A body it cannot read wraps invalid.
func decodeBody(r *http.Request, msg proto.Message, limit int, invalid error) error {
	body, err := io.ReadAll(io.LimitReader(r.Body, int64(limit)+1))
	if err != nil {
		return fmt.Errorf("%w: the body cannot be read", invalid)
	}
	if len(body) > limit {
		return fmt.Errorf("%w: the body is too large", invalid)
	}
	if len(body) == 0 {
		return nil
	}
	if strings.HasPrefix(r.Header.Get("Content-Type"), ContentTypeProtobuf) {
		err = proto.Unmarshal(body, msg)
	} else {
		err = unmarshalJSON.Unmarshal(body, msg)
	}
	if err != nil {
		return fmt.Errorf("%w: the body is not a valid message", invalid)
	}
	return nil
}

// failure is how the API answers a domain error: its status, its stable code, and a sentence that
// never repeats what the user wrote.
type failure struct {
	err     error
	status  int
	message string
}

var failures = []failure{
	{session.ErrNotFound, http.StatusNotFound, "the session does not exist"},
	{task.ErrNotFound, http.StatusNotFound, "the task of the session does not exist"},
	{item.ErrNotFound, http.StatusNotFound, "the item does not exist"},
	{user.ErrNotFound, http.StatusNotFound, "the user does not exist"},
	{card.ErrCardNotFound, http.StatusNotFound, "the session has no such card or asset"},
	{card.ErrCardNotWaiting, http.StatusConflict, "the card waits for no answer"},
	{card.ErrInvalidAnswer, http.StatusBadRequest, "the card refuses this answer"},
	{sessionservice.ErrPermissionNotFound, http.StatusNotFound, "the agent waits for no such answer"},
	{module.ErrModuleNotFound, http.StatusNotFound, "the session has no such module"},
	{module.ErrActionNotFound, http.StatusNotFound, "the module offers no such action"},
	// An image refused names its own code, so that the app says which part of the message was.
	{attachment.ErrInvalidImage, http.StatusBadRequest, ""},
	{sessionservice.ErrInvalidArgument, http.StatusBadRequest, ""},
	{executor.ErrConversationNotFound, http.StatusConflict, "the conversation of the session is gone"},
	{sessionservice.ErrFolderMissing, http.StatusConflict, "the folder of the session is gone"},
	{sessionservice.ErrUnavailable, http.StatusServiceUnavailable, "the agent cannot run"},
	{sessionservice.ErrShuttingDown, http.StatusServiceUnavailable, "the service is stopping"},
	{sessionservice.ErrSessionLive, http.StatusConflict, "another process still writes the conversation"},
	{sessionservice.ErrUnsupported, http.StatusNotImplemented, "the agent of the session cannot do it"},
	{sessionservice.ErrArchived, http.StatusConflict, "the session is archived"},
	{executor.ErrRefused, http.StatusConflict, "the agent refused"},
}

// maxReason bounds the reason of a refusal the API repeats.
const maxReason = 500

// truncate cuts text to at most limit bytes, on a rune boundary.
func truncate(text string, limit int) string {
	if len(text) <= limit {
		return text
	}
	cut := limit
	for cut > 0 && !utf8.RuneStart(text[cut]) {
		cut--
	}
	return text[:cut] + "…"
}

// describe returns the status, the code and the message of an error.
func describe(err error) (int, string, string) {
	for _, f := range failures {
		if !errors.Is(err, f.err) {
			continue
		}
		code, message := f.err.Error(), f.message
		if message == "" {
			// The text of an invalid argument says what the app got wrong, never what the user wrote.
			message = reason(err, code)
		}
		if refusal := executor.RefusalReason(err); refusal != "" {
			message += ": " + truncate(refusal, maxReason)
		}
		return f.status, code, message
	}
	return http.StatusInternalServerError, "INTERNAL", "the request failed"
}

// reason returns what an error says after its code: the envelope carries the code apart, and the
// steps the error was wrapped in on its way up say nothing to the app.
func reason(err error, code string) string {
	text := err.Error()
	if _, after, found := strings.Cut(text, code+": "); found && after != "" {
		return after
	}
	return "the request is not valid"
}

// agentScope reads the scope of a page of items by its name or its number, as protojson does. A
// scope this service does not know, of a later app, reads every agent.
func agentScope(value string) hubloov1.AgentScope {
	if number, ok := hubloov1.AgentScope_value[value]; ok {
		return hubloov1.AgentScope(number)
	}
	number, err := strconv.ParseInt(value, 10, 32)
	if _, known := hubloov1.AgentScope_name[int32(number)]; err != nil || !known {
		return hubloov1.AgentScope_AGENT_SCOPE_UNSPECIFIED
	}
	return hubloov1.AgentScope(number)
}

// intParam reads a number of a query, 0 when absent.
func intParam(value string) (int, error) {
	if value == "" {
		return 0, nil
	}
	n, err := strconv.Atoi(value)
	if err != nil || n < 0 || n > 1<<20 {
		return 0, fmt.Errorf("%w: %q is not a valid size", sessionservice.ErrInvalidArgument, value)
	}
	return n, nil
}
