package history_test

import (
	"testing"

	"github.com/rs/zerolog"
	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/bus"
	"github.com/hubloo/hubloo/internal/bus/memory"
	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/historytest"
)

func TestModuleClosesTheImporterWhenTheServiceStops(t *testing.T) {
	var (
		importer history.Importer
		publish  history.Publisher
	)
	app := fxtest.New(t,
		fx.Supply(zerolog.Nop()),
		fx.Provide(
			func() history.Source { return historytest.NewMemorySource() },
			func() history.Sink { return historytest.NewRecordingSink() },
			func() bus.Bus { return memory.New(1) },
		),
		history.Module, fx.Populate(&importer, &publish))

	app.RequireStart()
	require.NotNil(t, publish)
	app.RequireStop()

	require.ErrorIs(t, importer.Import(t.Context(), "usr_1", "a"), history.ErrImporterClosed)
}
