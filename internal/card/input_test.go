package card_test

import (
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/agenttools"
	"github.com/hubloo/hubloo/internal/card"
)

func TestRequiredTrimsAndBoundsTheValue(t *testing.T) {
	got, err := card.Required("title", "  Deploy  ", 6)
	require.NoError(t, err)
	assert.Equal(t, "Deploy", got)

	for name, value := range map[string]string{
		"empty":      "",
		"blank":      " \n\t",
		"too long":   "Deploys",
		"long emoji": strings.Repeat("a", 5) + "👨‍👩‍👧‍👦👨‍👩‍👧‍👦",
	} {
		t.Run(name, func(t *testing.T) {
			_, err := card.Required("title", value, 6)
			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
			assert.Contains(t, err.Error(), "title")
		})
	}
}

func TestRequiredCountsCharactersNotBytes(t *testing.T) {
	_, err := card.Required("title", "👨‍👩‍👧‍👦👨‍👩‍👧‍👦", 2)
	assert.NoError(t, err)
}

func TestInvalidWrapsTheInvalidInputError(t *testing.T) {
	err := card.Invalid("%d events, not %d", 31, 30)

	require.ErrorIs(t, err, agenttools.ErrInvalidInput)
	assert.Contains(t, err.Error(), "31 events, not 30")
}

func TestLinkOpensOnlyOverHTTP(t *testing.T) {
	for _, address := range []string{"http://example.com", "https://example.com/a?b=c#d"} {
		l, err := card.Link(" Run ", address)
		require.NoError(t, err)
		assert.Equal(t, "Run", l.GetLabel())
		assert.Equal(t, address, l.GetUrl())
	}

	for name, c := range map[string]struct{ label, url string }{
		"javascript": {"Run", "javascript:alert(1)"},
		"file":       {"Run", "file:///etc/passwd"},
		"no scheme":  {"Run", "example.com"},
		"no host":    {"Run", "https://"},
		"empty":      {"Run", ""},
		"userinfo":   {"Run", "https://evil@host.example/a"},
		"password":   {"Run", "https://user:pass@host.example/a"},
		"no label":   {"", "https://example.com"},
		"long label": {strings.Repeat("a", card.MaxLinkLabelLength+1), "https://example.com"},
		"long url":   {"Run", "https://example.com/" + strings.Repeat("a", card.MaxLinkURLLength)},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := card.Link(c.label, c.url)
			require.ErrorIs(t, err, agenttools.ErrInvalidInput)
		})
	}
}
