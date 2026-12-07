package tool_test

import (
	"context"
	"errors"
	"sync"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/mock"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/identity"
	"github.com/hubloo/hubloo/internal/serverkey"
	serverkeymocks "github.com/hubloo/hubloo/internal/serverkey/mocks"
	"github.com/hubloo/hubloo/internal/tool"
)

// fixed is a tool that always tells status.
type fixed tool.Status

func (f fixed) Status(context.Context) tool.Status { return tool.Status(f) }

// meeting is a tool that answers once every tool of its group was asked.
type meeting struct {
	name  string
	group *sync.WaitGroup
}

func (m meeting) Status(ctx context.Context) tool.Status {
	m.group.Done()
	done := make(chan struct{})
	go func() { m.group.Wait(); close(done) }()
	select {
	case <-done:
		return tool.Status{Name: m.name, Installed: true}
	case <-ctx.Done():
		return tool.Status{Name: m.name, Problem: tool.ProblemUnreachable}
	}
}

func TestStatusesAreByName(t *testing.T) {
	t.Parallel()
	tools := tool.NewTools([]tool.Tool{
		fixed{Name: "third", Installed: true}, fixed{Name: "colony", Installed: true}, fixed{Name: "other"},
	}, nil)

	statuses := tools.Statuses(t.Context())

	names := make([]string, 0, len(statuses))
	for _, status := range statuses {
		names = append(names, status.Name)
	}
	assert.Equal(t, []string{"colony", "other", "third"}, names)
}

func TestStatusesAskTheToolsTogether(t *testing.T) {
	t.Parallel()
	group := &sync.WaitGroup{}
	group.Add(2)
	tools := tool.NewTools([]tool.Tool{meeting{"a", group}, meeting{"b", group}}, nil)

	statuses := tools.Statuses(t.Context())

	require.Len(t, statuses, 2)
	assert.True(t, statuses[0].Installed, "a slow tool holds no other")
	assert.True(t, statuses[1].Installed)
}

func TestStatusesOfNoTool(t *testing.T) {
	t.Parallel()

	assert.Empty(t, tool.NewTools(nil, nil).Statuses(t.Context()))
}

func TestUsable(t *testing.T) {
	t.Parallel()

	assert.True(t, tool.Status{Installed: true}.Usable())
	assert.False(t, tool.Status{Installed: true, Problem: tool.ProblemOutdated}.Usable())
	assert.False(t, tool.Status{}.Usable(), "a tool not installed is not used")
}

func TestModuleGivesTheToolsOfTheGroup(t *testing.T) {
	t.Parallel()
	var tools tool.Tools
	app := fxtest.New(t, tool.Module,
		fx.Supply(fx.Annotate(serverkeymocks.NewOpener(t), fx.As(new(serverkey.Opener)))),
		fx.Provide(
			tool.AsTool(func() fixed { return fixed{Name: "colony", Installed: true} }),
			tool.AsTool(func() fixed { return fixed{Name: "other"} }),
		),
		fx.Populate(&tools),
	)
	app.RequireStart()
	defer app.RequireStop()

	assert.Len(t, tools.Statuses(t.Context()), 2)
}

// joining is a tool per user that records who joined it with which code, and answers status or
// err.
type joining struct {
	fixed
	name   string
	err    error
	joined []string
}

func (j *joining) Name() string { return j.name }

func (j *joining) Join(_ context.Context, userID, code string) (tool.Status, error) {
	j.joined = append(j.joined, userID+" "+code)
	return tool.Status(j.fixed), j.err
}

func TestJoinOpensTheSealedCodeAndJoinsTheToolOfTheName(t *testing.T) {
	t.Parallel()
	opener := serverkeymocks.NewOpener(t)
	opener.EXPECT().Open(mock.Anything, []byte("sealed"), tool.CodeInfo).Return([]byte("remember1:abc\n"), nil)
	other := &joining{name: "other"}
	remember := &joining{name: "remember", fixed: fixed{Name: "remember", Installed: true}}
	tools := tool.NewTools([]tool.Tool{fixed{Name: "colony"}, other, remember}, opener)

	status, err := tools.Join(t.Context(), tool.JoinRequest{Name: "remember", UserID: "usr_1", SealedCode: []byte("sealed")})

	require.NoError(t, err)
	assert.Equal(t, "remember", status.Name)
	assert.Equal(t, []string{"usr_1 remember1:abc\n"}, remember.joined)
	assert.Empty(t, other.joined)
}

func TestJoinTakesACodeInClearOnTheSocketAlone(t *testing.T) {
	t.Parallel()
	remember := &joining{name: "remember"}
	tools := tool.NewTools([]tool.Tool{remember}, serverkeymocks.NewOpener(t))
	req := tool.JoinRequest{Name: "remember", UserID: "usr_1", Code: "remember1:abc"}

	_, err := tools.Join(t.Context(), req)
	require.ErrorIs(t, err, tool.ErrInvalidArgument)
	assert.Empty(t, remember.joined, "a code in clear never comes from the network")

	_, err = tools.Join(identity.WithLocal(t.Context()), req)
	require.NoError(t, err)
	assert.Equal(t, []string{"usr_1 remember1:abc"}, remember.joined)
}

func TestJoinRefusesACodeItCannotRead(t *testing.T) {
	t.Parallel()
	opener := serverkeymocks.NewOpener(t)
	opener.EXPECT().Open(mock.Anything, []byte("forged"), tool.CodeInfo).Return(nil, serverkey.ErrUnsealable)
	opener.EXPECT().Open(mock.Anything, []byte("blank"), tool.CodeInfo).Return([]byte(" \n"), nil)
	opener.EXPECT().Open(mock.Anything, []byte("binary"), tool.CodeInfo).Return([]byte{0xff, 0xfe}, nil)
	remember := &joining{name: "remember"}
	tools := tool.NewTools([]tool.Tool{remember}, opener)
	local := identity.WithLocal(t.Context())

	for name, req := range map[string]tool.JoinRequest{
		"both":              {SealedCode: []byte("sealed"), Code: "remember1:abc"},
		"neither":           {},
		"unsealable":        {SealedCode: []byte("forged")},
		"blank":             {SealedCode: []byte("blank")},
		"binary":            {SealedCode: []byte("binary")},
		"blank in clear":    {Code: " \n\t"},
		"not text in clear": {Code: string([]byte{0xff, 0xfe})},
	} {
		req.Name, req.UserID = "remember", "usr_1"
		_, err := tools.Join(local, req)
		require.ErrorIs(t, err, tool.ErrInvalidArgument, name)
	}
	assert.Empty(t, remember.joined)
}

func TestJoinWithoutAnOpenerRefusesASealedCode(t *testing.T) {
	t.Parallel()
	tools := tool.NewTools([]tool.Tool{&joining{name: "remember"}}, nil)

	_, err := tools.Join(t.Context(), tool.JoinRequest{Name: "remember", SealedCode: []byte("sealed")})

	require.ErrorIs(t, err, tool.ErrInvalidArgument)
}

func TestJoinSaysWhyTheSealCannotBeOpened(t *testing.T) {
	t.Parallel()
	opener := serverkeymocks.NewOpener(t)
	opener.EXPECT().Open(mock.Anything, mock.Anything, tool.CodeInfo).Return(nil, errors.New("the key cannot be read"))
	tools := tool.NewTools([]tool.Tool{&joining{name: "remember"}}, opener)

	_, err := tools.Join(t.Context(), tool.JoinRequest{Name: "remember", SealedCode: []byte("sealed")})

	require.ErrorContains(t, err, "the key cannot be read")
	assert.NotErrorIs(t, err, tool.ErrInvalidArgument)
}

func TestJoinFindsNoToolOfAnotherNameNorOneNotPerUser(t *testing.T) {
	t.Parallel()
	tools := tool.NewTools([]tool.Tool{fixed{Name: "colony", Installed: true}, &joining{name: "remember"}}, nil)

	for _, name := range []string{"colony", "unknown", ""} {
		_, err := tools.Join(identity.WithLocal(t.Context()), tool.JoinRequest{Name: name, Code: "remember1:abc"})
		require.ErrorIs(t, err, tool.ErrNotFound, name)
	}
}

func TestJoinPassesOnWhatTheToolSays(t *testing.T) {
	t.Parallel()
	refused := &tool.RefusedError{Code: "PAIRING_REFUSED"}
	tools := tool.NewTools([]tool.Tool{&joining{name: "remember", err: refused}}, nil)

	_, err := tools.Join(identity.WithLocal(t.Context()), tool.JoinRequest{Name: "remember", Code: "remember1:abc"})

	require.ErrorIs(t, err, tool.ErrRefused)
	got, ok := errors.AsType[*tool.RefusedError](err)
	require.True(t, ok)
	assert.Equal(t, "PAIRING_REFUSED", got.Code)
	assert.Equal(t, "PAIRING_REFUSED", err.Error(), "a refusal tells its code alone")
}

func TestAProblemOfTheMachineTellsItsCodeAlone(t *testing.T) {
	t.Parallel()
	var err error = &tool.MachineError{Code: "INVALID_HOME"}

	require.ErrorIs(t, err, tool.ErrMachine)
	require.NotErrorIs(t, err, tool.ErrRefused)
	assert.Equal(t, "INVALID_HOME", err.Error())
}
