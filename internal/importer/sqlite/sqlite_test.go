package sqlite_test

import (
	"testing"

	"github.com/stretchr/testify/require"
	"go.uber.org/fx"
	"go.uber.org/fx/fxtest"

	"github.com/hubloo/hubloo/internal/database/sqlite/sqlitetest"
	"github.com/hubloo/hubloo/internal/importer"
	"github.com/hubloo/hubloo/internal/importer/importertest"
	"github.com/hubloo/hubloo/internal/importer/sqlite"
	usersqlite "github.com/hubloo/hubloo/internal/user/sqlite"
)

func TestContract(t *testing.T) {
	importertest.Run(t, func(t *testing.T) importertest.Repositories {
		db := sqlitetest.Open(t)
		return importertest.Repositories{Users: usersqlite.New(db), Settings: sqlite.New(db)}
	})
}

func TestAClosedDatabaseIsAnError(t *testing.T) {
	db := sqlitetest.Open(t)
	settings := sqlite.New(db)
	require.NoError(t, db.Close())

	_, err := settings.Get(t.Context(), "usr_1")
	require.ErrorContains(t, err, "read the settings")
	require.ErrorContains(t, settings.Put(t.Context(), "usr_1", importer.DefaultSettings), "store the settings")
}

func TestModuleProvidesTheRepository(t *testing.T) {
	var settings importer.SettingsRepository
	fxtest.New(t, fx.Supply(sqlitetest.Open(t)), sqlite.Module, fx.Populate(&settings)).RequireStart().RequireStop()

	require.NotNil(t, settings)
}
