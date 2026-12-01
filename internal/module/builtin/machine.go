package builtin

import (
	"context"
	"fmt"
	"strings"
	"sync"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/machine"
	"github.com/hubloo/hubloo/internal/module"
	"github.com/hubloo/hubloo/internal/module/view"
)

type machineBlock struct {
	machines machine.MachineService

	// mu guards name, read once: the name of a machine comes from a command, which the inspector
	// would otherwise run at each change of every session.
	mu   sync.Mutex
	name string
}

// NewMachine returns the block of the machine the session runs on, as machines names it: every
// session of the service runs on the machine of the service.
func NewMachine(machines machine.MachineService) module.Block {
	return &machineBlock{machines: machines}
}

func (*machineBlock) ID() string   { return "machine" }
func (*machineBlock) Order() int32 { return orderMachine }

// Requires lists nothing: the machine of the service is known for every session.
func (*machineBlock) Requires() []module.Capability { return nil }

func (b *machineBlock) Compute(ctx context.Context, _ module.Input) (*hubloov1.View, error) {
	name, err := b.machineName(ctx)
	if err != nil {
		return nil, err
	}
	if name == "" {
		return nil, nil
	}
	return view.Section("Machine", "", view.Row(&hubloov1.Row{Symbol: view.SymbolMachine, Text: name})), nil
}

// machineName returns the name of the machine, read once it is known: a name that cannot be read,
// or a blank one, is read again at the next run.
func (b *machineBlock) machineName(ctx context.Context) (string, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.name != "" {
		return b.name, nil
	}
	m, err := b.machines.Get(ctx)
	if err != nil {
		return "", fmt.Errorf("read the machine: %w", err)
	}
	b.name = strings.TrimSpace(m.GetName())
	return b.name, nil
}
