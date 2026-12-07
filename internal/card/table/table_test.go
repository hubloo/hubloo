package table

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	"github.com/hubloo/hubloo/internal/card/kindtest"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
)

// routes are the columns of a table of the slowest routes, and its JSON.
const routes = `[{"name":"Route","mono":true},{"name":"Calls","type":"number"},{"name":"p95","type":"number","unit":"ms"}]`

// rows returns the JSON of n valid rows of routes.
func rows(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = fmt.Sprintf(`["GET /v1/r%d",%d,%d.5]`, i, i*10, i)
	}
	return "[" + strings.Join(items, ",") + "]"
}

// columns returns the JSON of n valid text columns.
func columns(n int) string {
	items := make([]string, n)
	for i := range items {
		items[i] = fmt.Sprintf(`{"name":"c%d"}`, i)
	}
	return "[" + strings.Join(items, ",") + "]"
}

// withRow returns the JSON of a table of routes holding the one row given.
func withRow(row string) json.RawMessage {
	return json.RawMessage(`{"title":"Routes","columns":` + routes + `,"rows":[` + row + `]}`)
}

// withColumn returns the JSON of a table holding the one column given, and one empty row.
func withColumn(column string) json.RawMessage {
	return json.RawMessage(`{"title":"Routes","columns":[` + column + `],"rows":[[null]]}`)
}

// build decodes in as the agent's call would and builds its card.
func build(t *testing.T, in string) (card.Draft, error) {
	t.Helper()
	var decoded input
	err := agenttools.DecodeInput(agenttools.Invocation{Input: json.RawMessage(in)}, &decoded)
	require.NoError(t, err)
	return kind{}.Build(t.Context(), &kindtest.FakeSite{}, decoded)
}

func TestTheTableKeepsTheContractOfAKind(t *testing.T) {
	kindtest.Show(t, card.Kind[input](kind{}), kindtest.Case[input]{
		Valid: json.RawMessage(`{"title":"Slowest routes","columns":` + routes + `,` +
			`"rows":[["GET /v1/sessions",18204,812],["POST /v1/sessions/:id/prompt",4381,640],["GET /v1/history",null,402]],` +
			`"sort":{"column":"p95","descending":true}}`),
		Invalid: []json.RawMessage{
			json.RawMessage(`{"columns":` + routes + `,"rows":` + rows(1) + `}`),
			json.RawMessage(`{"title":"` + strings.Repeat("a", 121) + `","columns":` + routes + `,"rows":` + rows(1) + `}`),
			json.RawMessage(`{"title":"Routes","columns":[],"rows":[[]]}`),
			json.RawMessage(`{"title":"Routes","columns":` + columns(9) + `,"rows":[[1,2,3,4,5,6,7,8,9]]}`),
			json.RawMessage(`{"title":"Routes","columns":` + routes + `,"rows":[]}`),
			json.RawMessage(`{"title":"Routes","columns":` + routes + `,"rows":` + rows(201) + `}`),
			withColumn(`{"name":""}`),
			withColumn(`{"name":"` + strings.Repeat("a", 61) + `"}`),
			withColumn(`{"name":"Size","type":"bytes"}`),
			withColumn(`{"name":"Size","unit":"MB"}`),
			withColumn(`{"name":"Size","type":"number","unit":"` + strings.Repeat("m", 13) + `"}`),
			withColumn(`{"name":"Size","width":40}`),
			json.RawMessage(`{"title":"Routes","columns":[{"name":"a"},{"name":" a "}],"rows":[[1,2]]}`),
			withRow(`["GET /",1]`),
			withRow(`["GET /",1,2,3]`),
			withRow(`["GET /","many",2]`),
			withRow(`["GET /",true,2]`),
			withRow(`["GET /",1,1e999]`),
			withRow(`[{"path":"/"},1,2]`),
			withRow(`[["GET","/"],1,2]`),
			withRow(`["` + strings.Repeat("a", 201) + `",1,2]`),
			json.RawMessage(`{"title":"Routes","columns":` + routes + `,"rows":` + rows(1) + `,"sort":{"column":"p99"}}`),
			json.RawMessage(`{"title":"Routes","columns":` + routes + `,"rows":` + rows(1) + `,"sort":{"column":"p95","desc":true}}`),
			json.RawMessage(`{"title":"Routes","columns":` + routes + `,"rows":` + rows(1) + `,"color":"red"}`),
		},
		Body: func(d card.Draft) bool {
			tbl := d.Body.Table
			return tbl != nil && len(tbl.GetColumns()) == 3 && len(tbl.GetRows()) == 3 &&
				tbl.GetSort().GetColumn() == 2 && tbl.GetSort().GetDescending()
		},
	})
}

func TestTheTableTakesItsLimits(t *testing.T) {
	d, err := build(t, `{"title":"Routes","columns":`+columns(8)+`,"rows":[[1,2,3,4,5,6,7,8]]}`)
	require.NoError(t, err)
	assert.Len(t, d.Body.Table.GetColumns(), 8)

	d, err = build(t, `{"title":"Routes","columns":`+routes+`,"rows":`+rows(200)+`}`)
	require.NoError(t, err)
	assert.Len(t, d.Body.Table.GetRows(), 200)

	d, err = build(t, `{"title":"Routes","columns":[{"name":"Path"}],"rows":[["`+strings.Repeat("é", 200)+`"]]}`)
	require.NoError(t, err)
	assert.Equal(t, strings.Repeat("é", 200), d.Body.Table.GetRows()[0].GetCells()[0].GetText())
}

func TestTheFallbackIsTheTableInMarkdown(t *testing.T) {
	d, err := build(t, `{"title":"Slowest routes","columns":`+routes+`,`+
		`"rows":[["GET /v1/sessions",18204,812],["GET /a|b",null,0.25]]}`)

	require.NoError(t, err)
	assert.Equal(t, "Slowest routes", d.Title)
	assert.Equal(t, "tablecells", d.Symbol)
	assert.Equal(t, "| Route | Calls | p95 (ms) |\n"+
		"| --- | ---: | ---: |\n"+
		"| GET /v1/sessions | 18204 | 812 |\n"+
		`| GET /a\|b |  | 0.25 |`, d.Fallback)
}

func TestTheColumnsAreStoredAsNamed(t *testing.T) {
	d, err := build(t, `{"title":"Routes","columns":[`+
		`{"name":" Route ","mono":true},{"name":"Owner","type":"text"},{"name":"p95","type":"number","unit":" ms "}],`+
		`"rows":[["a","b",1]]}`)

	require.NoError(t, err)
	got := d.Body.Table.GetColumns()
	require.Len(t, got, 3)
	assert.Equal(t, "Route", got[0].GetName())
	assert.True(t, got[0].GetMono())
	assert.Equal(t, hubloov1.TableColumnType_TABLE_COLUMN_TYPE_TEXT, got[0].GetType(), "a column without type is text")
	assert.Equal(t, hubloov1.TableColumnType_TABLE_COLUMN_TYPE_TEXT, got[1].GetType())
	assert.Equal(t, hubloov1.TableColumnType_TABLE_COLUMN_TYPE_NUMBER, got[2].GetType())
	assert.Equal(t, "ms", got[2].GetUnit())
	assert.Nil(t, d.Body.Table.GetSort(), "a table without sort keeps the order of its rows")
}

func TestTheCellsAreStoredByTheTypeOfTheirColumn(t *testing.T) {
	d, err := build(t, `{"title":"Routes","columns":[{"name":"a"},{"name":"b"},{"name":"c"},{"name":"d","type":"number"}],`+
		`"rows":[["  two\nlines\t ",42,true,-1.5e3],["",null,"  ",null]]}`)

	require.NoError(t, err)
	first := d.Body.Table.GetRows()[0].GetCells()
	assert.Equal(t, "two lines", first[0].GetText(), "a cell holds one line, trimmed")
	assert.Equal(t, "42", first[1].GetText(), "a number in a text column keeps its words")
	assert.Equal(t, "true", first[2].GetText())
	assert.InDelta(t, -1500.0, first[3].GetNumber(), 1e-9)
	_, isNumber := first[3].GetValue().(*hubloov1.TableCell_Number)
	assert.True(t, isNumber)
	for i, c := range d.Body.Table.GetRows()[1].GetCells() {
		assert.Nil(t, c.GetValue(), "cell %d of the second row is empty", i+1)
	}
}

func TestTheSortIsStoredByTheIndexOfItsColumn(t *testing.T) {
	d, err := build(t, `{"title":"Routes","columns":`+routes+`,"rows":`+rows(2)+`,"sort":{"column":" Calls "}}`)

	require.NoError(t, err)
	assert.Equal(t, int32(1), d.Body.Table.GetSort().GetColumn())
	assert.False(t, d.Body.Table.GetSort().GetDescending())
}

func TestABadCellIsNamedByItsRowAndColumn(t *testing.T) {
	_, err := build(t, `{"title":"Routes","columns":`+routes+`,"rows":[["a",1,2],["b","many",2]]}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), `row 2: column "Calls"`)
	assert.Contains(t, err.Error(), `a number column takes numbers or null, not "many"`)
}

func TestABadColumnIsNamedByItsPlace(t *testing.T) {
	_, err := build(t, `{"title":"Routes","columns":[{"name":"a"},{"name":"b","type":"date"}],"rows":[[1,2]]}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "column 2")
}

func TestTheValuesOfARowMatchItsColumns(t *testing.T) {
	_, err := build(t, `{"title":"Routes","columns":`+routes+`,"rows":[["a",1]]}`)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "row 1")
	assert.Contains(t, err.Error(), "the row holds 2 values for 3 columns")
}
