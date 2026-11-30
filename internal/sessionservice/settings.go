package sessionservice

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// efforts and permissionModes are the values the agents accept; empty takes the default.
var (
	efforts         = map[string]bool{"": true, "low": true, "medium": true, "high": true, "xhigh": true, "max": true}
	permissionModes = map[string]bool{
		"": true, "default": true, "acceptEdits": true, "plan": true, "auto": true, "bypassPermissions": true,
	}
)

// modelFamilies are the families every model of the agents belongs to, whatever its provider
// names it: claude-opus-5-5, us.anthropic.claude-sonnet-5, sonnet[1m], opusplan.
var modelFamilies = []string{"fable", "opus", "sonnet", "haiku"}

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

// validateModel refuses a model of no known family, which the agent would silently replace by its
// default. Empty and default take the default; an ARN names a Bedrock inference profile, whose
// name says nothing of its model.
func validateModel(model string) error {
	name := strings.ToLower(model)
	if name == "" || name == "default" || strings.HasPrefix(name, "arn:") {
		return nil
	}
	for _, family := range modelFamilies {
		if strings.Contains(name, family) {
			return nil
		}
	}
	return fmt.Errorf("%w: unknown model %q", ErrInvalidArgument, model)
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

// validateCwd checks the folder a session runs in: the agent cannot start anywhere else than in a
// folder that exists.
func validateCwd(cwd string) error {
	if cwd == "" || !filepath.IsAbs(cwd) {
		return fmt.Errorf("%w: the folder must be an absolute path", ErrInvalidArgument)
	}
	info, err := os.Stat(cwd)
	switch {
	case err != nil:
		return fmt.Errorf("%w: the folder cannot be read: %w", ErrInvalidArgument, err)
	case !info.IsDir():
		return fmt.Errorf("%w: the folder is not a directory", ErrInvalidArgument)
	}
	return nil
}
