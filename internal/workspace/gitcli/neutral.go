package gitcli

import (
	"context"
	"maps"
	"slices"
	"strings"

	"github.com/hubloo/hubloo/internal/workspace"
)

// noneFound is the exit code of git config for a search that found nothing.
const noneFound = 1

// filtersOf returns the settings that turn off the filters the repository at root defines itself,
// which git status and git diff would run on its files. A filter of the repository that runs the
// very commands the user configured for all repositories, such as git-lfs installed in the
// repository too, is the user's and is kept.
func (g *gitCLI) filtersOf(ctx context.Context, root string) ([]workspace.GitSetting, error) {
	out, err := g.runExpecting(ctx, root, noneFound, "config", "--show-scope", "--includes", "-z", "--get-regexp", `^filter\.`)
	if exitCode(err) == noneFound {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	trusted := map[string]string{}
	own := map[string]map[string]string{}
	// Each setting is its scope, then its key and its value on two lines, each ended by a NUL.
	fields := strings.Split(out, "\x00")
	for i := 0; i+1 < len(fields); i += 2 {
		scope := fields[i]
		key, value, _ := strings.Cut(fields[i+1], "\n")
		name, variable, ok := filterKey(key)
		if !ok || variable == "required" {
			continue
		}
		switch scope {
		case "system", "global":
			trusted[key] = value
		case "local", "worktree":
			if own[name] == nil {
				own[name] = map[string]string{}
			}
			own[name][key] = value
		}
	}
	var settings []workspace.GitSetting
	for _, name := range slices.Sorted(maps.Keys(own)) {
		if !sameAs(own[name], trusted) {
			settings = append(settings, off(name)...)
		}
	}
	return settings, nil
}

// filterKey splits a key filter.<name>.<variable>; the name may hold dots.
func filterKey(key string) (name, variable string, ok bool) {
	rest, ok := strings.CutPrefix(key, "filter.")
	dot := strings.LastIndex(rest, ".")
	if !ok || dot <= 0 {
		return "", "", false
	}
	return rest[:dot], rest[dot+1:], true
}

// sameAs tells whether every setting of keys holds the value trusted holds for its key.
func sameAs(keys, trusted map[string]string) bool {
	for key, value := range keys {
		if t, ok := trusted[key]; !ok || t != value {
			return false
		}
	}
	return true
}

// off turns the filter name off: no command, and files read as they are rather than refused.
func off(name string) []workspace.GitSetting {
	prefix := "filter." + name + "."
	return []workspace.GitSetting{
		{Key: prefix + "clean"}, {Key: prefix + "smudge"}, {Key: prefix + "process"}, {Key: prefix + "required", Value: "false"},
	}
}
