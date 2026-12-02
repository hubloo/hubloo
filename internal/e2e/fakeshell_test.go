package e2e_test

// The fake login shell stands in for the shell of the user record: the test binary is the fake
// shell when it runs as zsh (see TestMain). Its startup files print noise, put shellBin first in
// PATH and export a few variables, among them one the shell has no say over; then it runs the
// command it is given in /bin/sh, as a login shell runs -c, and its logout file prints noise.

import (
	"context"
	"os"
	"os/exec"
	"strings"
)

// What the startup files of the fake shell export.
const (
	shellBin      = "/e2e/login-shell/bin"
	shellOverride = "E2E_OVERRIDE"
	shellAPIKey   = "sk-e2e-from-the-shell-0123456789"
)

// fakeShellMain is the main function of the fake login shell.
func fakeShellMain() {
	command := os.Args[len(os.Args)-1]
	if len(os.Args) < 3 || os.Args[len(os.Args)-2] != "-c" {
		return
	}
	_, _ = os.Stdout.WriteString("Last login: today on ttys001\n")
	_, _ = os.Stderr.WriteString("zsh: no job control in this shell\n")
	env := make([]string, 0, len(os.Environ())+4)
	for _, entry := range os.Environ() {
		if path, ok := strings.CutPrefix(entry, "PATH="); ok {
			entry = "PATH=" + shellBin + ":" + path
		}
		env = append(env, entry)
	}
	env = append(env, "E2E_FROM_SHELL=yes", shellOverride+"=shell", "ANTHROPIC_API_KEY="+shellAPIKey)
	cmd := exec.CommandContext(context.Background(), "/bin/sh", "-c", command)
	cmd.Env, cmd.Stdout, cmd.Stderr = env, os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		fakeExit(1)
	}
	_, _ = os.Stdout.WriteString("Saving session...completed.\n")
}
