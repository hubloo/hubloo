package userenv

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
)

// launchdVariables describe the job launchd runs, the service, and not the user: an agent that
// kept them would take itself for that job. They are dropped whatever gives them.
var launchdVariables = []string{
	"XPC_SERVICE_NAME", "XPC_FLAGS", "OSLogRateLimit", "LaunchInstanceID", "__CFBundleIdentifier",
}

// shellRunVariables describe the run of the shell that printed its environment, not the user:
// its folder, its depth and its last command.
var shellRunVariables = []string{"PWD", "OLDPWD", "SHLVL", "_"}

// servicePrefixes name the variables whose value the service decides: its own configuration, and
// those of Claude Code, which the settings of a session give and the service reads to know the
// provider, the account and the model of an agent. A shell that exported them would run an agent
// on a key or a provider the app does not show: the shell has no say over them, and the values of
// the service stay.
var servicePrefixes = []string{"HUBLOO_", "CLAUDE_", "ANTHROPIC_"}

// merge returns the environment of the agents: that of the service, overlaid with what the
// shell exported but for the variables the shell has no say over, without the variables of
// launchd, sorted.
func merge(service, shell []string) []string {
	vars := make(map[string]string, len(service)+len(shell))
	for _, entry := range service {
		if key, value, ok := strings.Cut(entry, "="); ok && key != "" && !slices.Contains(launchdVariables, key) {
			vars[key] = value
		}
	}
	for _, entry := range shell {
		key, value, ok := strings.Cut(entry, "=")
		if !ok || key == "" || slices.Contains(launchdVariables, key) || slices.Contains(shellRunVariables, key) ||
			hasAnyPrefix(key, servicePrefixes) {
			continue
		}
		vars[key] = value
	}
	env := make([]string, 0, len(vars))
	for key, value := range vars {
		env = append(env, key+"="+value)
	}
	slices.Sort(env)
	return env
}

// withToolDirs puts the folders of dirs that exist first in the PATH of env, ahead of those it
// held, each once. A folder under ~/ is left out without a home directory.
func withToolDirs(env []string, home string, dirs []string) []string {
	var path []string
	for _, dir := range dirs {
		if rest, ok := strings.CutPrefix(dir, "~/"); ok {
			if home == "" {
				continue
			}
			dir = filepath.Join(home, rest)
		}
		if info, err := os.Stat(dir); err == nil && info.IsDir() && !slices.Contains(path, dir) {
			path = append(path, dir)
		}
	}
	at := slices.IndexFunc(env, func(entry string) bool { return strings.HasPrefix(entry, "PATH=") })
	if at >= 0 {
		for dir := range strings.SplitSeq(strings.TrimPrefix(env[at], "PATH="), string(os.PathListSeparator)) {
			if dir != "" && !slices.Contains(path, dir) {
				path = append(path, dir)
			}
		}
		env = slices.Delete(env, at, at+1)
	}
	if len(path) == 0 {
		return env
	}
	env = append(env, "PATH="+strings.Join(path, string(os.PathListSeparator)))
	slices.Sort(env)
	return env
}

func hasAnyPrefix(key string, prefixes []string) bool {
	return slices.ContainsFunc(prefixes, func(prefix string) bool { return strings.HasPrefix(key, prefix) })
}
