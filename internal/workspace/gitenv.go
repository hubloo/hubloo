package workspace

import (
	"os"
	"strconv"
)

// GitSetting is a setting of the configuration git runs with, above every file of it.
type GitSetting struct {
	// Key is the name of the setting, such as core.fsmonitor.
	Key string
	// Value is its value; empty is a value too.
	Value string
}

// neutralGit are the settings every git command of the service runs with. The service reads,
// unasked and again and again, the folders its agents write in: the configuration of a
// repository, which an agent allowed to edit files can write, must not make git run a program of
// its own. These turn off the fsmonitor, the hooks, the pager, the check of signatures and every
// transport, so that a partial clone never fetches what it lacks with the programs it names.
var neutralGit = []GitSetting{
	{Key: "core.fsmonitor", Value: "false"},
	{Key: "core.hooksPath", Value: os.DevNull},
	{Key: "core.pager", Value: "cat"},
	{Key: "log.showSignature", Value: "false"},
	{Key: "protocol.allow", Value: "never"},
}

// GitEnvironment adds to env the neutral settings, then settings, the way git reads them from its
// environment, which, unlike -c, keeps a key and its value apart whatever they hold. It also
// keeps git from fetching a missing object and from asking for anything.
func GitEnvironment(env []string, settings ...GitSetting) []string {
	all := append(append([]GitSetting(nil), neutralGit...), settings...)
	env = append(env, "GIT_NO_LAZY_FETCH=1", "GIT_TERMINAL_PROMPT=0", "GIT_CONFIG_COUNT="+strconv.Itoa(len(all)))
	for i, s := range all {
		n := strconv.Itoa(i)
		env = append(env, "GIT_CONFIG_KEY_"+n+"="+s.Key, "GIT_CONFIG_VALUE_"+n+"="+s.Value)
	}
	return env
}
