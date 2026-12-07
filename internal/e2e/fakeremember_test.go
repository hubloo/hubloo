package e2e_test

// The fake remember stands in for the remember of the machine, which the service would otherwise
// find in the PATH of the agents and run for the default user, in the home and with the server of
// the user of the Mac: the test binary is the fake remember when it runs as remember (see
// TestMain). It says the home holds no pairing, unless the environment of the service names a
// folder in rememberRecords: it then says the user joined it, gives a plug, and appends each run of
// remember credentials to the file credentials of that folder, its arguments then what it read on
// its input.

import (
	"io"
	"os"
	"path/filepath"
	"strings"
)

// rememberRecords names, in the environment of the service, the folder of the records of a fake
// remember the user joined.
const rememberRecords = "E2E_REMEMBER_RECORDS"

// What the fake remember answers.
const (
	rememberNotJoined = `{"version":"v0.0.0-e2e","paired":false,"problem":"NOT_PAIRED"}`
	rememberJoined    = `{"version":"v0.0.0-e2e","paired":true,"server":"https://memory.example.com:7444",` +
		`"person":"ada","answers":true,"api":"v1","problem":""}`
	rememberHooks   = `{"SessionStart":[{"hooks":[{"type":"command","command":"/e2e/remember hook session-start"}]}]}`
	rememberServers = `{"remember":{"type":"stdio","command":"/e2e/remember","args":["mcp"]}}`
	rememberPlug    = `{"present":false,"hooks":` + rememberHooks + `,"mcp_servers":` + rememberServers +
		`,"env":{"CLAUDE_CODE_DISABLE_AUTO_MEMORY":"1"},"min_claude_code":"2.1.118"}`
)

// fakeRememberMain is the main function of the fake remember.
func fakeRememberMain() {
	records := os.Getenv(rememberRecords)
	command := ""
	if len(os.Args) > 1 {
		command = os.Args[1]
	}
	switch {
	case command == "--version":
		_, _ = os.Stdout.WriteString("remember v0.0.0-e2e\n")
	case command == "status" && records == "":
		_, _ = os.Stdout.WriteString(rememberNotJoined + "\n")
	case command == "status":
		_, _ = os.Stdout.WriteString(rememberJoined + "\n")
	case command == "plug" && records != "":
		_, _ = os.Stdout.WriteString(rememberPlug + "\n")
	case command == "credentials" && records != "":
		input, err := io.ReadAll(os.Stdin)
		if err != nil {
			fakeExit(1)
		}
		line := strings.Join(os.Args[1:], " ") + " " + strings.TrimSpace(string(input)) + "\n"
		file, err := os.OpenFile(filepath.Join(records, "credentials"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			fakeExit(1)
		}
		_, _ = file.WriteString(line)
		_ = file.Close()
		_, _ = os.Stdout.WriteString(`{"changed":true}` + "\n")
	default:
		_, _ = os.Stderr.WriteString("remember: unknown command\n")
		fakeExit(2)
	}
}
