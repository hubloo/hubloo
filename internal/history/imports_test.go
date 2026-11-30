package history_test

import (
	"testing"

	"github.com/stretchr/testify/assert"

	"github.com/hubloo/hubloo/internal/bus/memory"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/history"
)

func TestPublishOnBusPublishesEachEventInOrder(t *testing.T) {
	b := memory.New(8)
	sub := b.Subscribe("usr_1")
	defer sub.Close()
	events := []*hubloov1.Event{{Seq: 1}, {Seq: 2}}

	history.PublishOnBus(b)("usr_1", events)

	for _, want := range events {
		frame := <-sub.Frames()
		assert.Same(t, want, frame.GetEvent())
	}
}
