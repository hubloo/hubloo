package userenv

import (
	"path/filepath"
	"strings"

	"github.com/hubloo/hubloo/pkg/kit/system"
)

// FindInstalled returns the first executable named name in the PATH of environ, then where go
// install puts it: $GOBIN, the bin of each folder of $GOPATH, then ~/go/bin under home when home is
// not empty. Its links are resolved. The PATH of the service, which launchd gives, holds only the
// folders of the system: the tools the user installed are found in the environment of the agents.
func FindInstalled(sys system.System, environ []string, home, name string) (string, bool) {
	var dirs []string
	gobin, gopath := "", ""
	for _, entry := range environ {
		key, value, _ := strings.Cut(entry, "=")
		switch key {
		case "PATH":
			dirs = append(dirs, filepath.SplitList(value)...)
		case "GOBIN":
			gobin = value
		case "GOPATH":
			gopath = value
		}
	}
	dirs = append(dirs, gobin)
	for _, dir := range filepath.SplitList(gopath) {
		dirs = append(dirs, filepath.Join(dir, "bin"))
	}
	if home != "" {
		dirs = append(dirs, filepath.Join(home, "go", "bin"))
	}
	for _, dir := range dirs {
		if !filepath.IsAbs(dir) {
			continue
		}
		resolved, err := sys.EvalSymlinks(filepath.Join(dir, name))
		if err == nil && sys.IsExecutable(resolved) {
			return resolved, true
		}
	}
	return "", false
}
