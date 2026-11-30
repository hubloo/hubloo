package memory_test

import (
	"testing"

	"github.com/stretchr/testify/assert"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/bus/bustest"
	"github.com/hubloo/hubloo/internal/bus/memory"
)

func TestMemoryPassesTheContract(t *testing.T) {
	bustest.Run(t, memory.New)
}

func TestNewKeepsRoomForOneFrameAtLeast(t *testing.T) {
	b := memory.New(0)
	sub := b.Subscribe("usr_a")
	defer sub.Close()

	b.Publish("usr_a", bustest.Event(1))

	assert.Len(t, sub.Frames(), 1)
	assert.NoError(t, sub.Err())
}

func TestModuleProvidesTheBus(t *testing.T) {
	var got bus.Bus
	fxtest.New(t, memory.Module, fx.Populate(&got)).RequireStart().RequireStop()

	assert.NotNil(t, got)
}
