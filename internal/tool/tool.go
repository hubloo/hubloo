// Package tool knows the tools of the machine: the programs the service relies on beside its own,
// such as Colony, each telling whether it is installed, in which version, and why the service
// cannot use it when it cannot (docs/tools.md). Each tool lives with the domain that uses it; this
// package lists them all, for hubloo doctor and for the apps.
package tool

import (
	"context"
	"errors"
	"slices"
	"strings"
	"sync"

	"go.uber.org/fx"
)

// The problems of a tool installed that the service cannot use now.
const (
	// ProblemUnreachable: it does not answer, and cannot be started.
	ProblemUnreachable = "TOOL_UNREACHABLE"
	// ProblemIncompatible: it speaks no version of its API the service speaks.
	ProblemIncompatible = "TOOL_INCOMPATIBLE"
	// ProblemOutdated: it is too old for what the service needs of it.
	ProblemOutdated = "TOOL_OUTDATED"
	// ProblemNotJoined: a tool that is per user the asking user has not joined on this machine.
	ProblemNotJoined = "TOOL_NOT_JOINED"
)

var (
	// ErrNotFound is returned for a tool the machine does not know, or that is not per user when it
	// is asked to join a user.
	ErrNotFound = errors.New("TOOL_NOT_FOUND")
	// ErrNotInstalled is returned when the tool asked for is not installed on the machine.
	ErrNotInstalled = errors.New("TOOL_NOT_INSTALLED")
	// ErrUnreachable is returned when the tool, or its server, does not answer.
	ErrUnreachable = errors.New(ProblemUnreachable)
	// ErrRefused is returned when the server of a tool refuses a pairing code; the error that wraps
	// it is a RefusedError, which carries the stable code of the tool.
	ErrRefused = errors.New("TOOL_REFUSED")
)

// RefusedError is the refusal of a pairing code by the server of a tool, with the stable code the
// tool gave, such as PAIRING_REFUSED: never its sentence, which may quote what it was given.
type RefusedError struct {
	// Code is the stable code of the refusal, in the vocabulary of the tool.
	Code string
}

// Error is the code of the refusal.
func (e *RefusedError) Error() string { return e.Code }

// Is makes a RefusedError an ErrRefused.
func (e *RefusedError) Is(target error) bool { return target == ErrRefused }

// Status is what a tool is on the machine now.
type Status struct {
	// Name names the tool, stable and lowercase, such as colony.
	Name string
	// Title is its name as people read it, such as Colony.
	Title string
	// Installed tells whether the tool was found on the machine.
	Installed bool
	// Version is its version; empty when unknown.
	Version string
	// Path is its executable; empty when none was found.
	Path string
	// Problem is the stable code of why the service cannot use the tool installed now, one of the
	// Problem constants; empty when it can, or when the tool is not installed.
	Problem string
	// Reason says, in a sentence, why the service does not use the tool; empty when it does. It may
	// name folders of the user: it is shown to the user of the machine alone.
	Reason string
	// Account is where the tool keeps the work of the asking user, for a tool that is per user,
	// such as remember; nil otherwise, or while the user has joined no server of it.
	Account *Account
}

// Account is where a tool that is per user keeps the work of one user.
type Account struct {
	// Server is the address of its server, such as https://host:7444.
	Server string
	// Name is the name the server knows the user by.
	Name string
}

// Usable tells whether the service uses the tool: installed, without a problem.
func (s Status) Usable() bool {
	return s.Installed && s.Problem == ""
}

// Tool is a program of the machine the service relies on.
type Tool interface {
	// Status tells what the tool is on the machine now. It looks again for the tool when it may
	// have appeared or changed since the last time, which may take seconds: ctx bounds it. A tool
	// that is per user answers for the user ctx carries (identity.WithUser), for the default user
	// when it carries none.
	Status(ctx context.Context) Status
}

// Joiner is a tool that is per user: each user of the machine joins its server on their own, with a
// pairing code its server printed, and the tool keeps their work apart.
type Joiner interface {
	Tool
	// Name is the stable name of the tool, the one its Status gives.
	Name() string
	// Join joins userID to the server of the tool with code, and returns the tool as userID now
	// sees it: ErrNotInstalled, ErrUnreachable, or a RefusedError when the server refuses the code.
	// The code is a secret: never logged, stored nor quoted in an error.
	Join(ctx context.Context, userID, code string) (Status, error)
}

// Tools lists the tools of the machine.
type Tools interface {
	// Statuses tells what each tool is on the machine now, installed or not, by name.
	Statuses(ctx context.Context) []Status
	// Join joins userID to the server of the tool named name, a Joiner, with code: ErrNotFound for
	// a tool the machine does not know or that is not per user, otherwise as Joiner.Join.
	Join(ctx context.Context, name, userID, code string) (Status, error)
}

// Module provides the Tools of the service, from the tools of the group tools.
var Module = fx.Module("tool", fx.Provide(fx.Annotate(NewTools, fx.ParamTags(`group:"tools"`))))

// AsTool annotates the constructor of a tool so that Fx adds it to the Tools.
func AsTool(constructor any) any {
	return fx.Annotate(constructor, fx.As(new(Tool)), fx.ResultTags(`group:"tools"`))
}

type tools struct {
	tools []Tool
}

// NewTools returns the Tools that list tools, by name: Fx gives the tools of its group in an order
// of its own.
func NewTools(list []Tool) Tools {
	return &tools{tools: list}
}

// Statuses asks every tool at once, so that a slow one delays no other.
func (t *tools) Statuses(ctx context.Context) []Status {
	statuses := make([]Status, len(t.tools))
	var wg sync.WaitGroup
	for i, tool := range t.tools {
		wg.Go(func() { statuses[i] = tool.Status(ctx) })
	}
	wg.Wait()
	slices.SortFunc(statuses, func(a, b Status) int { return strings.Compare(a.Name, b.Name) })
	return statuses
}

// Join finds the tool by its name, without looking for it on the machine.
func (t *tools) Join(ctx context.Context, name, userID, code string) (Status, error) {
	for _, tool := range t.tools {
		joiner, ok := tool.(Joiner)
		if ok && joiner.Name() == name {
			return joiner.Join(ctx, userID, code) //nolint:wrapcheck // the tool says what failed
		}
	}
	return Status{}, ErrNotFound
}
