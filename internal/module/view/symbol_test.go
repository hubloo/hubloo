package view_test

import (
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// symbolLine is a line of the list of symbols in the comment of Row.symbol: two spaces of indent,
// the name, then what it draws.
var symbolLine = regexp.MustCompile(`^\s*//\s{3}(\S+)\s{2,}\S`)

// protoSymbols reads the names the comment of Row.symbol lists in view.proto.
func protoSymbols(t *testing.T) []string {
	t.Helper()
	data, err := os.ReadFile("../../../proto/hubloo/v1/view.proto")
	require.NoError(t, err)
	var names []string
	inRow := false
	for line := range strings.Lines(string(data)) {
		switch {
		case strings.HasPrefix(line, "message Row {"):
			inRow = true
		case inRow && strings.HasPrefix(strings.TrimSpace(line), "string symbol = 1;"):
			return names
		case inRow:
			if m := symbolLine.FindStringSubmatch(line); m != nil {
				names = append(names, m[1])
			}
		}
	}
	t.Fatal("the field symbol of Row is missing from view.proto")
	return nil
}

// goSymbols reads the values of the Symbol constants of symbol.go.
func goSymbols(t *testing.T) []string {
	t.Helper()
	file, err := parser.ParseFile(token.NewFileSet(), "symbol.go", nil, 0)
	require.NoError(t, err)
	var names []string
	ast.Inspect(file, func(n ast.Node) bool {
		spec, ok := n.(*ast.ValueSpec)
		if !ok {
			return true
		}
		for i, name := range spec.Names {
			lit, ok := spec.Values[i].(*ast.BasicLit)
			if !strings.HasPrefix(name.Name, "Symbol") || !ok || lit.Kind != token.STRING {
				continue
			}
			value, err := strconv.Unquote(lit.Value)
			require.NoError(t, err)
			names = append(names, value)
		}
		return true
	})
	return names
}

func TestTheSymbolsAreThoseTheViewLanguageLists(t *testing.T) {
	listed, declared := protoSymbols(t), goSymbols(t)

	require.NotEmpty(t, listed)
	slices.Sort(listed)
	slices.Sort(declared)
	assert.Equal(t, listed, declared)
}
