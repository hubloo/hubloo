package module

import (
	"cmp"
	"fmt"
	"slices"

	"go.uber.org/fx"
)

// Registry holds the blocks the service knows.
type Registry interface {
	// Blocks returns the blocks in their order.
	Blocks() []Block
	// Block returns the block of the identifier.
	Block(id string) (Block, bool)
}

// RegistryParams are the blocks Fx collects from the constructors annotated with AsBlock.
type RegistryParams struct {
	fx.In

	Blocks []Block `group:"blocks"`
}

type registry struct {
	blocks []Block
}

// NewRegistry returns the registry of the blocks; ErrDuplicateModule when two share an identifier.
func NewRegistry(p RegistryParams) (Registry, error) {
	seen := make(map[string]bool, len(p.Blocks))
	for _, b := range p.Blocks {
		if seen[b.ID()] {
			return nil, fmt.Errorf("register %s: %w", b.ID(), ErrDuplicateModule)
		}
		seen[b.ID()] = true
	}
	blocks := slices.Clone(p.Blocks)
	// The identifier breaks ties so the order never depends on the order Fx collected them in.
	slices.SortFunc(blocks, func(a, b Block) int {
		return cmp.Or(cmp.Compare(a.Order(), b.Order()), cmp.Compare(a.ID(), b.ID()))
	})
	return &registry{blocks: blocks}, nil
}

func (r *registry) Blocks() []Block {
	return slices.Clone(r.blocks)
}

func (r *registry) Block(id string) (Block, bool) {
	for _, b := range r.blocks {
		if b.ID() == id {
			return b, true
		}
	}
	return nil, false
}
