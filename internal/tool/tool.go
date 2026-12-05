// Package tool knows the tools of the machine: the programs the service relies on beside its own,
// such as Colony, each telling whether it is installed, in which version, and why the service
// cannot use it when it cannot (docs/tools.md). Each tool lives with the domain that uses it; this
// package lists them all, for hubloo doctor and for the apps.
package tool

import (
	"context"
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
)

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
}

// Usable tells whether the service uses the tool: installed, without a problem.
func (s Status) Usable() bool {
	return s.Installed && s.Problem == ""
}

// Tool is a program of the machine the service relies on.
type Tool interface {
	// Status tells what the tool is on the machine now. It looks again for the tool when it may
	// have appeared or changed since the last time, which may take seconds: ctx bounds it.
	Status(ctx context.Context) Status
}

// Tools lists the tools of the machine.
type Tools interface {
	// Statuses tells what each tool is on the machine now, installed or not, by name.
	Statuses(ctx context.Context) []Status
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
