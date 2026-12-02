package runner

import (
	"testing"

	"github.com/stretchr/testify/assert"
)

func TestAStatIsReadPastAnyNameOfItsProcess(t *testing.T) {
	stat := "4242 (a (strange) name) S 7 4242 4242 0 -1 4194560 1 0 0 0 0 0 0 0 20 0 1 0 98765 1 2 3"

	p, ok := parseStat([]byte(stat))

	assert.True(t, ok)
	assert.Equal(t, proc{pid: 4242, ppid: 7, pgid: 4242, start: 98765}, p)
}

func TestAStatThatCannotBeReadOrOfAZombieIsNoProcess(t *testing.T) {
	for name, stat := range map[string]string{
		"no name":   "4242 S 7 4242",
		"no pid":    "x (sleep) S 7 4242 4242 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 98765",
		"short":     "4242 (sleep) S 7 4242",
		"no parent": "4242 (sleep) S x 4242 4242 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 98765",
		"zombie":    "4242 (sleep) Z 7 4242 4242 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 98765",
		"bad start": "4242 (sleep) S 7 4242 4242 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 soon",
	} {
		t.Run(name, func(t *testing.T) {
			_, ok := parseStat([]byte(stat))
			assert.False(t, ok)
		})
	}
}
