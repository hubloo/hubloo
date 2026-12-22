package session

import (
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// Redact returns a copy of s fit to leave the service, through an answer or an event: its settings
// keep the names of the environment variables and of the connectors with empty values, and neither
// the settings of Claude Code, which may hold keys too, nor sealed secrets. The app writes those
// secrets and never reads them back. The fields are copied one by one, so that a field added to
// the messages stays inside the service until it is added here. s is left untouched, and a nil s
// stays nil.
func Redact(s *hubloov1.Session) *hubloov1.Session {
	if s == nil {
		return nil
	}
	return &hubloov1.Session{
		Id:                    s.GetId(),
		MachineId:             s.GetMachineId(),
		Kind:                  s.GetKind(),
		Title:                 s.GetTitle(),
		State:                 s.GetState(),
		Cwd:                   s.GetCwd(),
		Settings:              RedactSettings(s.GetSettings()),
		Unread:                s.GetUnread(),
		Archived:              s.GetArchived(),
		ArchivedAutomatically: s.GetArchivedAutomatically(),
		ParentSessionId:       s.GetParentSessionId(),
		ForkedFromSessionId:   s.GetForkedFromSessionId(),
		CreateTime:            proto.CloneOf(s.GetCreateTime()),
		UpdateTime:            proto.CloneOf(s.GetUpdateTime()),
		PendingPermissions:    clones(s.GetPendingPermissions()),
		Summary:               s.GetSummary(),
		Failure:               proto.CloneOf(s.GetFailure()),
		EffortPending:         s.GetEffortPending(),
		Imported:              s.GetImported(),
		IsLive:                s.GetIsLive(),
		Deleted:               s.GetDeleted(),
		Git:                   proto.CloneOf(s.GetGit()),
		Worksite:              proto.CloneOf(s.GetWorksite()),
		TaskId:                s.GetTaskId(),
		TaskRole:              s.GetTaskRole(),
		TaskStart:             s.GetTaskStart(),
	}
}

// clones returns a deep copy of requests, nil for none.
func clones(requests []*hubloov1.PermissionRequest) []*hubloov1.PermissionRequest {
	if len(requests) == 0 {
		return nil
	}
	out := make([]*hubloov1.PermissionRequest, 0, len(requests))
	for _, r := range requests {
		out = append(out, proto.CloneOf(r))
	}
	return out
}

// RedactSettings returns settings without their secrets, as Redact gives them; nil stays nil.
func RedactSettings(settings *hubloov1.SessionSettings) *hubloov1.SessionSettings {
	if settings == nil {
		return nil
	}
	return &hubloov1.SessionSettings{
		Model:          settings.GetModel(),
		Effort:         settings.GetEffort(),
		PermissionMode: settings.GetPermissionMode(),
		Env:            names(settings.GetEnv()),
		ArchiveOnMerge: settings.GetArchiveOnMerge(),
		Credentials:    names(settings.GetCredentials()),
		Worksite:       settings.Worksite,
	}
}

// names returns the keys of values, each with an empty value.
func names(values map[string]string) map[string]string {
	if len(values) == 0 {
		return nil
	}
	out := make(map[string]string, len(values))
	for name := range values {
		out[name] = ""
	}
	return out
}
