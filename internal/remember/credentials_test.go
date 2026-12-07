package remember_test

import (
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/remember"
)

const apiKey = "sk-ant-api03-never-on-a-command-line"

func TestSetCredentialsGivesTheKeyOnTheInputOfRemember(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.answer(t, "credentials", `{"changed": true}`, "", 0)

	changed, err := r.cli.SetCredentials(t.Context(), "usr_ada",
		remember.Credentials{APIKey: apiKey, BaseURL: "https://gateway.example.com"})

	require.NoError(t, err)
	assert.True(t, changed)
	assert.Equal(t, []string{"credentials set claude-code --json --base-url https://gateway.example.com"}, r.fake.lines(t, "calls"))
	assert.Equal(t, apiKey+"\n", r.fake.input(t, "credentials"))
	assert.Equal(t, []string{r.dataDir + "/remember/usr_ada"}, r.fake.lines(t, "homes"))
}

func TestSetCredentialsWithoutABaseURLTakesTheDefaultOne(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	for out, want := range map[string]bool{`{"changed": false}`: false, "": false, `{"changed": true}`: true} {
		r.fake.answer(t, "credentials", out, "", 0)

		changed, err := r.cli.SetCredentials(t.Context(), defaultUser, remember.Credentials{APIKey: apiKey})

		require.NoError(t, err)
		assert.Equal(t, want, changed, out)
	}
	for _, call := range r.fake.lines(t, "calls") {
		assert.Equal(t, "credentials set claude-code --json", call)
	}
}

func TestSetCredentialsFailsWithTheRunOfRemember(t *testing.T) {
	t.Parallel()
	r := newRig(t)
	r.fake.answer(t, "credentials", "", "the server refused "+apiKey+": UNAUTHENTICATED", 1)

	_, err := r.cli.SetCredentials(t.Context(), defaultUser, remember.Credentials{APIKey: apiKey})

	var runErr *remember.RunError
	require.ErrorAs(t, err, &runErr)
	assert.True(t, runErr.Has("UNAUTHENTICATED"))
	assert.NotContains(t, err.Error(), apiKey)
}

func TestRemoveCredentialsTakesThemBack(t *testing.T) {
	t.Parallel()
	r := newRig(t)

	require.NoError(t, r.cli.RemoveCredentials(t.Context(), "usr_ada"))

	assert.Equal(t, []string{"credentials remove claude-code"}, r.fake.lines(t, "calls"))
	assert.Empty(t, r.fake.input(t, "credentials"))

	r.fake.answer(t, "credentials", "", "", 1)
	require.Error(t, r.cli.RemoveCredentials(t.Context(), defaultUser))
}

func TestCredentialsOfASessionAreItsKeyAndTheAddressOfItsAPI(t *testing.T) {
	t.Parallel()
	assert.Equal(t, remember.Credentials{APIKey: apiKey, BaseURL: "https://gateway"}, remember.CredentialsOf(map[string]string{
		remember.APIKeyVariable: apiKey, remember.BaseURLVariable: "https://gateway", "OTHER": "x",
	}))
	assert.Equal(t, remember.Credentials{}, remember.CredentialsOf(map[string]string{remember.BaseURLVariable: "https://gateway"}),
		"an address without a key gives no credentials")
	assert.Equal(t, remember.Credentials{}, remember.CredentialsOf(nil))
}

func TestCredentialsNeverPrintTheirValues(t *testing.T) {
	t.Parallel()
	for creds, want := range map[remember.Credentials]string{
		{}:               "no credentials",
		{APIKey: apiKey}: "an API key",
		{APIKey: apiKey, BaseURL: "https://u:p@gw"}: "an API key and a base URL",
	} {
		printed := fmt.Sprintf("%v %+v %#v %s", creds, creds, creds, creds)
		assert.Equal(t, strings.Repeat(want+" ", 4), printed+" ")
		assert.NotContains(t, printed, "u:p")
	}
}
