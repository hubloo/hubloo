package history_test

import (
	"testing"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/historytest"
)

func TestMemoryImporter(t *testing.T) {
	historytest.ImporterContract(t, func(_ *testing.T, source history.Source, sink history.Sink) history.Importer {
		return history.NewMemoryImporter(source, sink, zerolog.Nop())
	})
}
