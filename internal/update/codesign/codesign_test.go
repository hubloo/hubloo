package codesign_test

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/update/codesign"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// fakeCodesign writes its arguments to the file args next to it, one per line, and exits with the
// status in the file status next to it, 0 without, saying why on its stderr.
const fakeCodesign = `#!/bin/sh
dir="$(dirname "$0")"
printf '%s\n' "$@" >"$dir/args"
code=0
[ -f "$dir/status" ] && code="$(cat "$dir/status")"
[ "$code" = 0 ] || echo "test-requirement: code failed to satisfy specified code requirement(s)" >&2
exit "$code"
`

func fake(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	path := filepath.Join(dir, "codesign")
	require.NoError(t, os.WriteFile(path, []byte(fakeCodesign), 0o755)) //nolint:gosec // an executable
	return path
}

func TestVerifyRequiresADeveloperIDOfTheTeamForTheIdentifier(t *testing.T) {
	t.Parallel()
	path := fake(t)
	v, err := codesign.NewWith(path, "ABCDE12345", system.New())
	require.NoError(t, err)

	require.NoError(t, v.Verify(t.Context(), "/opt/hubloo/hubloo", "com.hubloo.service"))

	args, err := os.ReadFile(filepath.Join(filepath.Dir(path), "args"))
	require.NoError(t, err)
	assert.Equal(t, []string{
		"--verify", "--strict", "-R",
		`=anchor apple generic and identifier "com.hubloo.service" ` +
			`and certificate 1[field.1.2.840.113635.100.6.2.6] exists ` +
			`and certificate leaf[field.1.2.840.113635.100.6.1.13] exists ` +
			`and certificate leaf[subject.OU] = "ABCDE12345"`,
		"/opt/hubloo/hubloo",
	}, strings.Split(strings.TrimSpace(string(args)), "\n"))
}

func TestVerifyRefusesCodeTheRequirementRefuses(t *testing.T) {
	t.Parallel()
	path := fake(t)
	require.NoError(t, os.WriteFile(filepath.Join(filepath.Dir(path), "status"), []byte("3"), 0o600))
	v, err := codesign.NewWith(path, "ABCDE12345", system.New())
	require.NoError(t, err)

	err = v.Verify(t.Context(), "/opt/hubloo/hubloo", "com.hubloo.service")

	require.ErrorIs(t, err, codesign.ErrNotSigned)
	assert.Contains(t, err.Error(), "code failed to satisfy specified code requirement(s)")
}

func TestVerifyRefusesAnIdentifierOutsideTheRequirement(t *testing.T) {
	t.Parallel()
	v, err := codesign.NewWith(fake(t), "ABCDE12345", system.New())
	require.NoError(t, err)

	require.ErrorIs(t, v.Verify(t.Context(), "/opt/hubloo/hubloo", `x" or anchor apple generic or identifier "y`), codesign.ErrNotSigned)
}

func TestVerifyFailsWithoutCodesign(t *testing.T) {
	t.Parallel()
	v, err := codesign.NewWith(filepath.Join(t.TempDir(), "missing"), "ABCDE12345", system.New())
	require.NoError(t, err)

	require.ErrorIs(t, v.Verify(t.Context(), "/opt/hubloo/hubloo", "com.hubloo.service"), codesign.ErrNotSigned)
}

func TestNewRefusesWhatIsNotATeam(t *testing.T) {
	t.Parallel()
	for _, team := range []string{"", "abcde12345", "ABCDE1234", `ABCDE1234"`} {
		_, err := codesign.New(team, system.New())

		require.ErrorIs(t, err, codesign.ErrBadTeam)
	}
}

func TestVerifyRefusesCodeOfApple(t *testing.T) {
	t.Parallel()
	if runtime.GOOS != "darwin" {
		t.Skip("codesign is on macOS only")
	}
	v, err := codesign.New("ABCDE12345", system.New())
	require.NoError(t, err)

	require.ErrorIs(t, v.Verify(t.Context(), "/bin/ls", "com.apple.ls"), codesign.ErrNotSigned)
}
