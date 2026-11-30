package project

import (
	"path"
	"strings"
)

// Reaction is what a command the agent ran may have changed.
type Reaction struct {
	// Git tells that the command may have changed the git state of the session: a commit, a push,
	// a checkout. The Tracker reads it again at once.
	Git bool
	// PullRequest tells that the command may have changed the pull request of the branch: a push,
	// gh pr create, gh pr merge. The connectors should read it again.
	PullRequest bool
}

// readOnlyGit are the git commands that never change the state of a repository.
var readOnlyGit = map[string]bool{
	"blame": true, "cat-file": true, "describe": true, "diff": true, "grep": true, "help": true,
	"log": true, "ls-files": true, "ls-remote": true, "ls-tree": true, "rev-list": true,
	"rev-parse": true, "shortlog": true, "show": true, "status": true, "version": true,
}

// gitOptionsWithValue are the options of git, before its command, whose value is the next word.
var gitOptionsWithValue = map[string]bool{
	"-C": true, "-c": true, "--config-env": true, "--exec-path": true, "--git-dir": true,
	"--namespace": true, "--work-tree": true,
}

// readOnlyPullRequest are the gh pr commands that change nothing.
var readOnlyPullRequest = map[string]bool{
	"checks": true, "diff": true, "list": true, "status": true, "view": true,
}

// wrappers are the commands that run the command after them, with the options of each that take
// the next word as their value.
var wrappers = map[string]map[string]bool{
	"command": {}, "exec": {}, "nohup": {}, "time": {},
	"env":  {"-C": true, "-S": true, "-u": true},
	"sudo": {"-C": true, "-D": true, "-T": true, "-U": true, "-g": true, "-h": true, "-p": true, "-r": true, "-t": true, "-u": true},
}

// separators end a simple command: lists, pipelines, background jobs and subshells.
var separators = strings.NewReplacer("&&", "\n", "||", "\n", ";", "\n", "|", "\n", "&", "\n", "(", "\n", ")", "\n")

// Classify tells what a shell command may have changed, from the git and gh commands it runs,
// wherever they stand in a pipeline or a list.
func Classify(command string) Reaction {
	var r Reaction
	for _, words := range commands(command) {
		switch path.Base(words[0]) {
		case "git":
			if sub := gitCommand(words[1:]); sub != "" && !readOnlyGit[sub] {
				r.Git = true
				r.PullRequest = r.PullRequest || sub == "push"
			}
		case "gh":
			if len(words) >= 3 && words[1] == "pr" && !readOnlyPullRequest[words[2]] {
				r.PullRequest = true
				r.Git = r.Git || words[2] == "merge" || words[2] == "checkout"
			}
		}
	}
	return r
}

// commands splits a shell command into the words of each simple command, the commands of its
// substitutions included, without the variables set before each and the wrappers that run it.
func commands(command string) [][]string {
	outer, inner := substitutions(strings.ReplaceAll(command, "\\\n", " "))
	var out [][]string
	for _, c := range append([]string{outer}, inner...) {
		for line := range strings.SplitSeq(separators.Replace(c), "\n") {
			if words := simple(strings.Fields(line)); len(words) > 0 {
				out = append(out, words)
			}
		}
	}
	return out
}

// substitutions replaces each command substitution of s, $(…) or `…`, by a word, and returns the
// commands they held.
func substitutions(s string) (string, []string) {
	var (
		b     strings.Builder
		inner []string
	)
	for i := 0; i < len(s); {
		switch {
		case strings.HasPrefix(s[i:], "$("):
			end := closing(s, i+2)
			o, in := substitutions(s[i+2 : end])
			inner = append(append(inner, o), in...)
			b.WriteString("_")
			i = end + 1
		case s[i] == '`':
			end := len(s)
			if n := strings.IndexByte(s[i+1:], '`'); n >= 0 {
				end = i + 1 + n
			}
			inner = append(inner, s[i+1:end])
			b.WriteString("_")
			i = end + 1
		default:
			b.WriteByte(s[i])
			i++
		}
	}
	return b.String(), inner
}

// closing returns the index of the parenthesis that closes the one before start, or the length of
// s when none does.
func closing(s string, start int) int {
	depth := 1
	for j := start; j < len(s); j++ {
		switch s[j] {
		case '(':
			depth++
		case ')':
			depth--
			if depth == 0 {
				return j
			}
		}
	}
	return len(s)
}

// simple drops from the words of a simple command the variables set before it and the wrappers
// that run it, with their options.
func simple(words []string) []string {
	for len(words) > 0 {
		options, wrapper := wrappers[words[0]]
		switch {
		case isAssignment(words[0]):
			words = words[1:]
		case wrapper:
			words = words[1:]
			for len(words) > 0 && strings.HasPrefix(words[0], "-") {
				if options[words[0]] && len(words) > 1 {
					words = words[1:]
				}
				words = words[1:]
			}
		default:
			return words
		}
	}
	return nil
}

func isAssignment(word string) bool {
	name, _, ok := strings.Cut(word, "=")
	return ok && name != "" && !strings.HasPrefix(name, "-")
}

// gitCommand returns the command of a git invocation, past its options, or "" without one.
func gitCommand(args []string) string {
	for i := 0; i < len(args); i++ {
		switch {
		case gitOptionsWithValue[args[i]]:
			i++
		case strings.HasPrefix(args[i], "-"):
		default:
			return args[i]
		}
	}
	return ""
}
