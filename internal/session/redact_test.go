package session_test

import (
	"slices"
	"testing"

	"github.com/stretchr/testify/assert"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/types/known/timestamppb"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/session"
)

// full is a session with every field set, its settings holding secrets.
func full() *hubloov1.Session {
	return &hubloov1.Session{
		Id: "ses_1", MachineId: "mch_1", Kind: "claude_code", Title: "Fix", Cwd: "/work",
		State:  hubloov1.SessionState_SESSION_STATE_FAILED,
		Unread: true, Archived: true, ArchivedAutomatically: true, ParentSessionId: "ses_0", ForkedFromSessionId: "ses_f", Summary: "Done",
		EffortPending: true, Imported: true, IsLive: true, Deleted: true,
		Git:        &hubloov1.GitState{SessionId: "ses_1", Branch: "fix"},
		Worksite:   &hubloov1.Worksite{Provider: "colony", Name: "ses-1", Dir: "/colony/envs/ses-1"},
		TaskId:     "tsk_1",
		TaskRole:   hubloov1.TaskRole_TASK_ROLE_CHAT,
		TaskStart:  hubloov1.TaskStart_TASK_START_INTENTION,
		CreateTime: timestamppb.Now(), UpdateTime: timestamppb.Now(),
		PendingPermissions: []*hubloov1.PermissionRequest{{RequestId: "per_1", ToolName: "Bash"}},
		Failure:            &hubloov1.SessionFailure{Kind: hubloov1.NoticeKind_NOTICE_KIND_FAILED, Code: "AGENT_FAILED"},
		Settings: &hubloov1.SessionSettings{
			Model: "opus", Effort: "high", PermissionMode: "plan", ArchiveOnMerge: true,
			Env:                map[string]string{"ANTHROPIC_API_KEY": "sk-secret"},
			Credentials:        map[string]string{"github": "ghu-token"},
			ClaudeSettingsJson: `{"apiKeyHelper":"x"}`,
			SealedSecrets:      []byte("sealed"),
			Worksite:           proto.String("colony"),
		},
	}
}

func fieldNames(fields protoreflect.FieldDescriptors) []string {
	names := make([]string, 0, fields.Len())
	for i := range fields.Len() {
		names = append(names, string(fields.Get(i).Name()))
	}
	slices.Sort(names)
	return names
}

// Every field of a session is set in full, so that one Redact forgets to copy fails the test; a
// new field fails it too until the test and Redact say what becomes of it.
func TestRedactCopiesEverySessionFieldButTheSecretsOfItsSettings(t *testing.T) {
	s := full()
	set := 0
	s.ProtoReflect().Range(func(protoreflect.FieldDescriptor, protoreflect.Value) bool { set++; return true })
	assert.Equal(t, s.ProtoReflect().Descriptor().Fields().Len(), set, "full sets every field of a session")

	got := session.Redact(s)

	want := full()
	want.CreateTime, want.UpdateTime = s.GetCreateTime(), s.GetUpdateTime()
	want.Settings = &hubloov1.SessionSettings{
		Model: "opus", Effort: "high", PermissionMode: "plan", ArchiveOnMerge: true,
		Env: map[string]string{"ANTHROPIC_API_KEY": ""}, Credentials: map[string]string{"github": ""},
		Worksite: proto.String("colony"),
	}
	assert.True(t, proto.Equal(want, got), "got %v", got)
	assert.Equal(t, "sk-secret", s.GetSettings().GetEnv()["ANTHROPIC_API_KEY"], "the session is left as is")
	assert.NotSame(t, s.GetPendingPermissions()[0], got.GetPendingPermissions()[0])
}

// The fields of the settings are each copied or redacted on purpose: a new one fails this test.
func TestRedactSettingsSaysWhatBecomesOfEveryField(t *testing.T) {
	copied := []string{"archive_on_merge", "effort", "model", "permission_mode", "worksite"}
	namesOnly := []string{"credentials", "env"}
	dropped := []string{"claude_settings_json", "sealed_secrets"}
	all := slices.Concat(copied, namesOnly, dropped)
	slices.Sort(all)

	assert.Equal(t, all, fieldNames((&hubloov1.SessionSettings{}).ProtoReflect().Descriptor().Fields()))
	got := session.RedactSettings(full().GetSettings()).ProtoReflect()
	for _, name := range dropped {
		assert.False(t, got.Has(got.Descriptor().Fields().ByName(protoreflect.Name(name))), name)
	}
	for _, name := range namesOnly {
		value := got.Get(got.Descriptor().Fields().ByName(protoreflect.Name(name))).Map()
		assert.Equal(t, 1, value.Len(), name)
		value.Range(func(_ protoreflect.MapKey, v protoreflect.Value) bool {
			assert.Empty(t, v.String(), name)
			return true
		})
	}
}

func TestRedactKeepsNil(t *testing.T) {
	assert.Nil(t, session.Redact(nil))
	assert.Nil(t, session.RedactSettings(nil))
	assert.Nil(t, session.Redact(&hubloov1.Session{Id: "ses_1"}).GetSettings())
	assert.Nil(t, session.RedactSettings(&hubloov1.SessionSettings{Model: "m"}).GetEnv())
}
