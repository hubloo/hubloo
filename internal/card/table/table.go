// Package table is the card of the tool show_table: rows of values under named columns, which the
// reader sorts by a column and copies as CSV or Markdown.
package table

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"

	"go.uber.org/fx"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

// Module provides the tool show_table in the group of agenttools; it needs the card.Cards.
var Module = fx.Module("card-table", fx.Provide(agenttools.AsTool(New)))

const (
	// MaxTitleLength is the most characters the title of the table holds.
	MaxTitleLength = 120
	// MaxColumns is the most columns a table holds: the card never scrolls sideways, so its
	// columns share the width of the conversation.
	MaxColumns = 8
	// MaxColumnNameLength is the most characters the name of a column holds.
	MaxColumnNameLength = 60
	// MaxUnitLength is the most characters the unit of a column holds.
	MaxUnitLength = 12
	// MaxRows is the most rows a table holds.
	MaxRows = 200
	// MaxCellLength is the most characters the text of a cell holds.
	MaxCellLength = 200
)

// types are the types of column the agent names, by the type they stand for.
var types = map[string]hubloov1.TableColumnType{
	"text":   hubloov1.TableColumnType_TABLE_COLUMN_TYPE_TEXT,
	"number": hubloov1.TableColumnType_TABLE_COLUMN_TYPE_NUMBER,
}

// lineBreaks folds the line breaks and tabs of a text onto one line, which a cell draws.
var lineBreaks = strings.NewReplacer("\r\n", " ", "\n", " ", "\r", " ", "\t", " ")

// New returns the tool show_table, which shows its cards through cards.
func New(cards card.Cards) agenttools.Tool {
	return card.AsTool[input](kind{}, cards)
}

// input is what the agent gives show_table.
type input struct {
	Title   string              `json:"title"`
	Columns []column            `json:"columns"`
	Rows    [][]json.RawMessage `json:"rows"`
	Sort    *order              `json:"sort"`
}

// column is one column of the input.
type column struct {
	Name string `json:"name"`
	Type string `json:"type"`
	Unit string `json:"unit"`
	Mono bool   `json:"mono"`
}

// order is the sort of the input: a column, by its name.
type order struct {
	Column     string `json:"column"`
	Descending bool   `json:"descending"`
}

// kind is the Kind of the cards of show_table.
type kind struct{}

var _ card.Kind[input] = kind{}

func (kind) Tool() card.Tool {
	return card.Tool{
		Name: "show_table",
		Description: "Shows a card with a table: rows of values under named columns, which the user " +
			"sorts by a column and copies as CSV or Markdown. Use it for results too long for a " +
			"Markdown table in your answer, such as the rows of a query, an export or files with their " +
			"sizes; keep a table of a few rows in Markdown. Give numbers as numbers in a number column, " +
			"which the app writes in the language of the user and sorts by value.",
		InputSchema: json.RawMessage(`{"type":"object","properties":{` +
			`"title":{"type":"string","description":"What the table holds, a few words.","minLength":1,"maxLength":120},` +
			`"columns":{"type":"array","description":"The columns, in the order to show them.","minItems":1,"maxItems":8,` +
			`"items":{"type":"object","properties":{` +
			`"name":{"type":"string","description":"The header of the column, unique in the table.","minLength":1,"maxLength":60},` +
			`"type":{"type":"string","enum":["text","number"],"description":"number for values to compare, ` +
			`aligned right and sorted by value; text otherwise, such as names, identifiers or years. text when omitted."},` +
			`"unit":{"type":"string","description":"The unit of a number column, such as ms or %, shown in its header.","maxLength":12},` +
			`"mono":{"type":"boolean","description":"Draw the cells in a monospaced font, as paths, routes or identifiers."}},` +
			`"required":["name"],"additionalProperties":false}},` +
			`"rows":{"type":"array","description":"The rows, in the order to show them. Each holds one value per column, ` +
			`in the order of the columns: a string, a number, a boolean, or null for an empty cell; a number column ` +
			`takes numbers or null.","minItems":1,"maxItems":200,` +
			`"items":{"type":"array","minItems":1,"maxItems":8,` +
			`"items":{"type":["string","number","boolean","null"]}}},` +
			`"sort":{"type":"object","description":"The column the table opens sorted by; the order of the rows when omitted.",` +
			`"properties":{` +
			`"column":{"type":"string","description":"The name of the column."},` +
			`"descending":{"type":"boolean","description":"Sort from the largest value to the smallest, or from Z to A."}},` +
			`"required":["column"],"additionalProperties":false}},` +
			`"required":["title","columns","rows"],"additionalProperties":false}`),
	}
}

func (kind) Build(_ context.Context, _ card.Site, in input) (card.Draft, error) {
	title, err := card.Required("title", in.Title, MaxTitleLength)
	if err != nil {
		return card.Draft{}, err
	}
	if len(in.Columns) == 0 || len(in.Columns) > MaxColumns {
		return card.Draft{}, card.Invalid("the table needs 1 to %d columns, not %d", MaxColumns, len(in.Columns))
	}
	if len(in.Rows) == 0 || len(in.Rows) > MaxRows {
		return card.Draft{}, card.Invalid("the table needs 1 to %d rows, not %d", MaxRows, len(in.Rows))
	}
	body := &hubloov1.TableCard{Columns: make([]*hubloov1.TableColumn, 0, len(in.Columns))}
	// names holds the index of each column by its name, which the sort reads.
	names := make(map[string]int32, len(in.Columns))
	var index int32
	for i, c := range in.Columns {
		built, err := buildColumn(c)
		if err != nil {
			return card.Draft{}, fmt.Errorf("column %d: %w", i+1, err)
		}
		if _, taken := names[built.GetName()]; taken {
			return card.Draft{}, card.Invalid("two columns are named %q: name each column once", built.GetName())
		}
		names[built.GetName()] = index
		index++
		body.Columns = append(body.Columns, built)
	}
	body.Rows = make([]*hubloov1.TableRow, 0, len(in.Rows))
	for i, r := range in.Rows {
		built, err := buildRow(r, body.GetColumns())
		if err != nil {
			return card.Draft{}, fmt.Errorf("row %d: %w", i+1, err)
		}
		body.Rows = append(body.Rows, built)
	}
	if in.Sort != nil {
		sorted, ok := names[strings.TrimSpace(in.Sort.Column)]
		if !ok {
			return card.Draft{}, card.Invalid("the sort names the column %q, which the table does not have", in.Sort.Column)
		}
		body.Sort = &hubloov1.TableSort{Column: sorted, Descending: in.Sort.Descending}
	}
	return card.Draft{
		Title:    title,
		Fallback: markdown(body),
		Symbol:   "tablecells",
		Body:     card.Body{Table: body},
	}, nil
}

// buildColumn checks c and makes its message.
func buildColumn(c column) (*hubloov1.TableColumn, error) {
	name, err := card.Required("name", oneLine(c.Name), MaxColumnNameLength)
	if err != nil {
		return nil, err
	}
	typ := hubloov1.TableColumnType_TABLE_COLUMN_TYPE_TEXT
	if c.Type != "" {
		var ok bool
		if typ, ok = types[c.Type]; !ok {
			return nil, card.Invalid("the type %q is neither text nor number", c.Type)
		}
	}
	unit := strings.TrimSpace(oneLine(c.Unit))
	switch {
	case !text.Fits(unit, MaxUnitLength):
		return nil, card.Invalid("the unit has more than %d characters", MaxUnitLength)
	case unit != "" && typ != hubloov1.TableColumnType_TABLE_COLUMN_TYPE_NUMBER:
		return nil, card.Invalid("a unit fits a number column only: set its type to number, or write the unit in the cells")
	}
	return &hubloov1.TableColumn{Name: name, Type: typ, Unit: unit, Mono: c.Mono}, nil
}

// buildRow checks the values of a row against the columns and makes its message.
func buildRow(values []json.RawMessage, columns []*hubloov1.TableColumn) (*hubloov1.TableRow, error) {
	if len(values) != len(columns) {
		return nil, card.Invalid("the row holds %d values for %d columns: give one value per column, null for an empty cell",
			len(values), len(columns))
	}
	row := &hubloov1.TableRow{Cells: make([]*hubloov1.TableCell, 0, len(values))}
	for i, v := range values {
		cell, err := buildCell(v, columns[i].GetType() == hubloov1.TableColumnType_TABLE_COLUMN_TYPE_NUMBER)
		if err != nil {
			return nil, fmt.Errorf("column %q: %w", columns[i].GetName(), err)
		}
		row.Cells = append(row.Cells, cell)
	}
	return row, nil
}

// buildCell makes the cell of a JSON value: a number in a number column, text otherwise, and an
// empty cell for null or an empty string.
func buildCell(value json.RawMessage, number bool) (*hubloov1.TableCell, error) {
	value = bytes.TrimSpace(value)
	switch {
	case len(value) == 0 || string(value) == "null":
		return &hubloov1.TableCell{}, nil
	case value[0] == '{' || value[0] == '[':
		return nil, card.Invalid("a cell holds a string, a number, a boolean or null, not an object or an array")
	case number:
		return numberCell(value)
	}
	var s string
	if value[0] == '"' {
		if err := json.Unmarshal(value, &s); err != nil {
			return nil, card.Invalid("the string of the cell is not valid JSON")
		}
	} else {
		// A number or a boolean in a text column keeps the words the agent wrote.
		s = string(value)
	}
	s = strings.TrimSpace(oneLine(s))
	switch {
	case s == "":
		return &hubloov1.TableCell{}, nil
	case !text.Fits(s, MaxCellLength):
		return nil, card.Invalid("the cell has more than %d characters", MaxCellLength)
	}
	return &hubloov1.TableCell{Value: &hubloov1.TableCell_Text{Text: s}}, nil
}

// numberCell makes the cell of a number column from value, which must be a JSON number.
func numberCell(value json.RawMessage) (*hubloov1.TableCell, error) {
	if c := value[0]; c != '-' && (c < '0' || c > '9') {
		return nil, card.Invalid("a number column takes numbers or null, not %s", text.Head(string(value), 40))
	}
	n, err := strconv.ParseFloat(string(value), 64)
	if errors.Is(err, strconv.ErrRange) {
		return nil, card.Invalid("the number %s is too large", text.Head(string(value), 40))
	}
	if err != nil {
		return nil, card.Invalid("the number %s is not valid", text.Head(string(value), 40))
	}
	return &hubloov1.TableCell{Value: &hubloov1.TableCell_Number{Number: n}}, nil
}

// oneLine returns s with its line breaks and tabs folded into spaces.
func oneLine(s string) string {
	return lineBreaks.Replace(s)
}

// markdown writes the table as a Markdown table: its fallback text, in the order of its rows.
func markdown(t *hubloov1.TableCard) string {
	var b strings.Builder
	header := make([]string, 0, len(t.GetColumns()))
	rule := make([]string, 0, len(t.GetColumns()))
	for _, c := range t.GetColumns() {
		name := c.GetName()
		if c.GetUnit() != "" {
			name += " (" + c.GetUnit() + ")"
		}
		header = append(header, escape(name))
		if c.GetType() == hubloov1.TableColumnType_TABLE_COLUMN_TYPE_NUMBER {
			rule = append(rule, "---:")
		} else {
			rule = append(rule, "---")
		}
	}
	writeLine(&b, header)
	writeLine(&b, rule)
	cells := make([]string, len(t.GetColumns()))
	for _, r := range t.GetRows() {
		for i, c := range r.GetCells() {
			cells[i] = cellText(c)
		}
		writeLine(&b, cells)
	}
	return strings.TrimSuffix(b.String(), "\n")
}

// writeLine writes one line of a Markdown table.
func writeLine(b *strings.Builder, cells []string) {
	b.WriteString("| ")
	b.WriteString(strings.Join(cells, " | "))
	b.WriteString(" |\n")
}

// cellText is the text of a cell in the fallback: its number in the shortest form that reads it
// back, its text escaped, nothing for an empty cell.
func cellText(c *hubloov1.TableCell) string {
	switch v := c.GetValue().(type) {
	case *hubloov1.TableCell_Number:
		return strconv.FormatFloat(v.Number, 'f', -1, 64)
	case *hubloov1.TableCell_Text:
		return escape(v.Text)
	}
	return ""
}

// escape keeps a pipe of text from ending its cell of a Markdown table.
func escape(s string) string {
	return strings.ReplaceAll(s, "|", `\|`)
}
