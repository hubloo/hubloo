// Package codesign checks the code signature of a binary with the codesign of macOS.
package codesign

import (
	"context"
	"errors"
	"fmt"
	"os/exec"
	"regexp"
	"strings"

	"github.com/hubloo/hubloo/internal/update"
	"github.com/hubloo/hubloo/pkg/kit/system"
)

// Codesign is the codesign of macOS.
const Codesign = "/usr/bin/codesign"

var (
	// ErrBadTeam is returned for a team that is not a team identifier of Apple.
	ErrBadTeam = errors.New("BAD_TEAM")
	// ErrNotSigned is returned for code that is not signed as required.
	ErrNotSigned = errors.New("NOT_SIGNED")
)

var (
	team       = regexp.MustCompile(`^[A-Z0-9]{10}$`)
	identifier = regexp.MustCompile(`^[A-Za-z0-9.-]+$`)
)

type verifier struct {
	codesign string
	team     string
	sys      system.System
}

// New returns the CodeVerifier that requires a Developer ID Application certificate of team,
// checked with the codesign of macOS.
func New(team string, sys system.System) (update.CodeVerifier, error) {
	return NewWith(Codesign, team, sys)
}

// NewWith returns the CodeVerifier New returns, running the codesign at path.
func NewWith(path, teamID string, sys system.System) (update.CodeVerifier, error) {
	if !team.MatchString(teamID) {
		return nil, fmt.Errorf("the team %q is not ten capitals or digits: %w", teamID, ErrBadTeam)
	}
	return &verifier{codesign: path, team: teamID, sys: sys}, nil
}

// requirement is the code requirement of a Developer ID Application certificate of the team,
// for the code of the identifier: a certificate Apple issued, whose intermediate is the one of the
// Developer ID and whose leaf is a Developer ID Application of the team.
func (v *verifier) requirement(id string) string {
	return fmt.Sprintf(`=anchor apple generic and identifier "%s" `+
		`and certificate 1[field.1.2.840.113635.100.6.2.6] exists `+
		`and certificate leaf[field.1.2.840.113635.100.6.1.13] exists `+
		`and certificate leaf[subject.OU] = "%s"`, id, v.team)
}

func (v *verifier) Verify(ctx context.Context, path, id string) error {
	if !identifier.MatchString(id) {
		return fmt.Errorf("the identifier %q: %w", id, ErrNotSigned)
	}
	_, err := v.sys.Output(ctx, v.codesign, "--verify", "--strict", "-R", v.requirement(id), path)
	if err == nil {
		return nil
	}
	said := err.Error()
	var exit *exec.ExitError
	if errors.As(err, &exit) && len(exit.Stderr) > 0 {
		said = strings.Join(strings.Fields(string(exit.Stderr)), " ")
	}
	return fmt.Errorf("%s is not signed by a Developer ID of the team %s as %s: %s: %w", path, v.team, id, said, ErrNotSigned)
}
