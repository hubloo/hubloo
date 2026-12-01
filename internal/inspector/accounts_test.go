package inspector_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/inspector"
)

func TestAccountsNameTheAccountOfASession(t *testing.T) {
	t.Parallel()
	env := func(name, value string) *hubloov1.SessionSettings {
		return &hubloov1.SessionSettings{Env: map[string]string{name: value}}
	}
	written := func(json string) *hubloov1.SessionSettings {
		return &hubloov1.SessionSettings{ClaudeSettingsJson: json}
	}
	unshared := []string{
		"ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN",
		"CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
	}
	type want struct {
		account    string
		subscribed bool
	}
	cases := []struct {
		name     string
		settings *hubloov1.SessionSettings
		want     want
	}{
		{"no settings", nil, want{"", true}},
		{"no variable", env("CLAUDE_CODE_MAX_OUTPUT_TOKENS", "1000"), want{"", true}},
		{"a config dir", env("CLAUDE_CONFIG_DIR", "/Users/me/.claude-work"), want{"/Users/me/.claude-work", true}},
		{"a config dir to clean", env("CLAUDE_CONFIG_DIR", "/Users/me/./.claude-work/"), want{"/Users/me/.claude-work", true}},
		{"a config dir under ~", env("CLAUDE_CONFIG_DIR", "~/.claude-work"), want{"/Users/me/.claude-work", true}},
		{"the default config dir", env("CLAUDE_CONFIG_DIR", "/Users/me/.claude/"), want{"", true}},
		{"the default config dir under ~", env("CLAUDE_CONFIG_DIR", "~/.claude"), want{"", true}},
		{"a relative config dir", env("CLAUDE_CONFIG_DIR", ".claude-work"), want{"", false}},
		{"a config dir in settings.json", written(`{"env":{"CLAUDE_CONFIG_DIR":"/Users/me/.claude-work"}}`), want{"/Users/me/.claude-work", true}},
		{"a key helper", written(`{"apiKeyHelper":"~/bin/key.sh"}`), want{"", false}},
		{"a blank key helper", written(`{"apiKeyHelper":"  "}`), want{"", true}},
		{"a switch off", env("CLAUDE_CODE_USE_BEDROCK", "0"), want{"", true}},
		{"settings.json that is no JSON", written(`{`), want{"", true}},
		{
			"a key beside a config dir",
			&hubloov1.SessionSettings{
				Env:                map[string]string{"CLAUDE_CONFIG_DIR": "/Users/me/.claude-work"},
				ClaudeSettingsJson: `{"env":{"ANTHROPIC_API_KEY":"sk-secret"}}`,
			},
			want{"", false},
		},
	}
	for _, name := range unshared {
		cases = append(cases,
			struct {
				name     string
				settings *hubloov1.SessionSettings
				want     want
			}{name + " in the environment", env(name, "1"), want{"", false}},
			struct {
				name     string
				settings *hubloov1.SessionSettings
				want     want
			}{name + " in settings.json", written(`{"env":{"` + name + `":"1"}}`), want{"", false}},
		)
	}
	accounts := inspector.NewAccounts("/Users/me", "")
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			t.Parallel()
			account, subscribed := accounts.Of(c.settings)
			assert.Equal(t, c.want, want{account, subscribed})
		})
	}
}

func TestTheConfigDirOfTheServiceIsTheDefaultAccount(t *testing.T) {
	t.Parallel()
	accounts := inspector.NewAccounts("/Users/me", "/Users/me/.config/claude")

	account, subscribed := accounts.Of(&hubloov1.SessionSettings{Env: map[string]string{"CLAUDE_CONFIG_DIR": "~/.config/claude"}})
	assert.Empty(t, account)
	assert.True(t, subscribed)
	account, _ = accounts.Of(&hubloov1.SessionSettings{Env: map[string]string{"CLAUDE_CONFIG_DIR": "/Users/me/.claude"}})
	assert.Equal(t, "/Users/me/.claude", account, "~/.claude is another account once the service runs elsewhere")
}

func TestWithoutAHomeAConfigDirUnderItNamesNoAccount(t *testing.T) {
	t.Parallel()
	accounts := inspector.NewAccounts("", "")

	_, subscribed := accounts.Of(&hubloov1.SessionSettings{Env: map[string]string{"CLAUDE_CONFIG_DIR": "~/.claude"}})
	assert.False(t, subscribed)
	account, subscribed := accounts.Of(&hubloov1.SessionSettings{Env: map[string]string{"CLAUDE_CONFIG_DIR": "/opt/claude"}})
	assert.Equal(t, "/opt/claude", account)
	assert.True(t, subscribed)
}
