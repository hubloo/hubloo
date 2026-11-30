package historytest_test

import (
	"testing"

	"github.com/rs/zerolog"

	"github.com/hubloo/hubloo/internal/history"
	"github.com/hubloo/hubloo/internal/history/historytest"
)

func TestImporterContract(t *testing.T) {
	historytest.ImporterContract(t, func(_ *testing.T, source history.Source, sink history.Sink) history.Importer {
		return history.NewMemoryImporter(source, sink, zerolog.Nop())
	})
}

func TestSinkContract(t *testing.T) {
	historytest.SinkContract(t, func(*testing.T) historytest.SinkUnderTest {
		sink := historytest.NewRecordingSink()
		return historytest.SinkUnderTest{Sink: sink, Announced: sink.Announced, Resets: sink.Resets}
	})
}
