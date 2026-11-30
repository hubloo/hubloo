package sessionservice

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"unicode"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// efforts and permissionModes are the values the agents accept; empty takes the default.
var (
	efforts         = map[string]bool{"": true, "low": true, "medium": true, "high": true, "xhigh": true, "max": true}
	permissionModes = map[string]bool{
		"": true, "default": true, "acceptEdits": true, "plan": true, "auto": true, "bypassPermissions": true,
	}
)

// maxModelLength bounds the name of a model: the longest, an ARN of Bedrock, holds a few
// hundred characters.
const maxModelLength = 512

// ExecutorSettings returns the settings an agent runs with: never the credentials of the
// connectors, which stay in the service. The fields are copied one by one, so that a field added
// to the settings never reaches an agent until it is added here.
func ExecutorSettings(settings *hubloov1.SessionSettings) *hubloov1.SessionSettings {
	return &hubloov1.SessionSettings{
		Model:              settings.GetModel(),
		Effort:             settings.GetEffort(),
		PermissionMode:     settings.GetPermissionMode(),
		Env:                settings.GetEnv(),
		ClaudeSettingsJson: settings.GetClaudeSettingsJson(),
	}
}

// validate checks what the app may get wrong in the settings of a session.
func validate(settings *hubloov1.SessionSettings) error {
	if err := validateModel(settings.GetModel()); err != nil {
		return err
	}
	if err := validateEffort(settings.GetEffort()); err != nil {
		return err
	}
	return validatePermissionMode(settings.GetPermissionMode())
}

// validateModel refuses a model no agent could take: blank, or holding a space or a control
// character. Any other name may be one a gateway, a deployment or a later family offers, which only
// the agent knows: empty takes the default.
func validateModel(model string) error {
	if model == "" {
		return nil
	}
	if len(model) > maxModelLength || strings.IndexFunc(model, func(r rune) bool {
		return unicode.IsSpace(r) || unicode.IsControl(r)
	}) >= 0 {
		return fmt.Errorf("%w: malformed model %q", ErrInvalidArgument, truncate(model, maxModelLength))
	}
	return nil
}

func validateEffort(effort string) error {
	if !efforts[effort] {
		return fmt.Errorf("%w: unknown effort %q", ErrInvalidArgument, effort)
	}
	return nil
}

func validatePermissionMode(mode string) error {
	if !permissionModes[mode] {
		return fmt.Errorf("%w: unknown permission mode %q", ErrInvalidArgument, mode)
	}
	return nil
}

func validateCwd(cwd string) error {
	if cwd == "" || !filepath.IsAbs(cwd) {
		return fmt.Errorf("%w: the folder must be an absolute path", ErrInvalidArgument)
	}
	return nil
}

// resolveFolder returns a folder as the agent and git name it, through its symbolic links: /tmp is
// /private/tmp on macOS, and a session named after the link would miss its project and its paths.
// A folder that cannot be resolved, as one gone, is kept as given.
func resolveFolder(cwd string) string {
	resolved, err := filepath.EvalSymlinks(cwd)
	if err != nil {
		return filepath.Clean(cwd)
	}
	return resolved
}

// checkFolder checks that the folder a session runs in exists: the agent cannot start anywhere
// else.
func checkFolder(cwd string) error {
	info, err := os.Stat(cwd)
	switch {
	case err != nil:
		return fmt.Errorf("%w: the folder cannot be read: %w", ErrInvalidArgument, err)
	case !info.IsDir():
		return fmt.Errorf("%w: the folder is not a directory", ErrInvalidArgument)
	}
	return nil
}
