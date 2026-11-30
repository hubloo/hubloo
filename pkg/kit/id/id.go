// Package id generates the identifiers of the records: TypeIDs, whose prefix names the type of the
// record (mch_ machine, ses_ session, …) and whose suffix sorts by creation time.
package id

import (
	"fmt"

	"go.jetify.com/typeid"
)

// New returns a new identifier with the given prefix.
func New(prefix string) (string, error) {
	tid, err := typeid.WithPrefix(prefix)
	if err != nil {
		return "", fmt.Errorf("generate an identifier with the prefix %q: %w", prefix, err)
	}
	return tid.String(), nil
}

// HasPrefix tells whether s is a valid identifier with the given prefix.
func HasPrefix(s, prefix string) bool {
	tid, err := typeid.FromString(s)
	return err == nil && tid.Prefix() == prefix
}
