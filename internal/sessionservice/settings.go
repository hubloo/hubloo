package sessionservice

import (
	"fmt"
	"path/filepath"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// efforts and permissionModes are the values the agents accept; empty takes the default.
var (
	efforts         = map[string]bool{"": true, "low": true, "medium": true, "high": true, "xhigh": true, "max": true}
	permissionModes = map[string]bool{
		"": true, "default": true, "acceptEdits": true, "plan": true, "auto": true, "bypassPermissions": true,
	}
)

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
	if err := validateEffort(settings.GetEffort()); err != nil {
		return err
	}
	return validatePermissionMode(settings.GetPermissionMode())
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
