// Package pairing pairs a person with the service: the codes `hubloo pair` makes over the socket,
// and the pairing of the key of a person with one over the network (docs/remote.md).
package pairing

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"
	"unicode"

	"golang.org/x/text/runes"
	"golang.org/x/text/transform"
	"golang.org/x/text/unicode/norm"
	"google.golang.org/protobuf/proto"

	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/internal/transport"
	"github.com/hubloo/hubloo/internal/user"
)

const (
	// CodePrefix starts the text of every code, and names the version of its format.
	CodePrefix = "hubloo1:"
	// IDPrefix is the prefix of the TypeID of a code.
	IDPrefix = "pcd"
	// SecretSize is the size of the secret of a code, in bytes.
	SecretSize = 32
	// Lifetime is how long a code serves after it is made.
	Lifetime = 10 * time.Minute
	// MaxWrongProofs is how many wrong proofs burn a code.
	MaxWrongProofs = 5
	// MaxPending is how many codes may be pending at once.
	MaxPending = 10
	// Readable is how long a code stays readable once it is no longer pending.
	Readable = 10 * time.Minute
	// MaxNameLength bounds the name of a person, in characters.
	MaxNameLength = 32
	// FallbackName names a new person whose display name leaves nothing a name may hold.
	FallbackName = "person"
	// proofContext starts what the proof of a pairing signs.
	proofContext = "hubloo-pair-v1"
)

var (
	// ErrNotFound is returned for a code the service does not know.
	ErrNotFound = errors.New("PAIRING_NOT_FOUND")
	// ErrNotPending is returned when cancelling a code no longer pending.
	ErrNotPending = errors.New("PAIRING_NOT_PENDING")
	// ErrRefused is returned for a pairing the service refuses: an unknown code, one used, expired,
	// cancelled or burnt, a wrong proof, or a client certificate that does not hold the key. The
	// network answers each alike, so that nobody learns which.
	ErrRefused = errors.New("PAIRING_REFUSED")
	// ErrNoPublicURL is returned when making a code without HUBLOO_PUBLIC_URL: the app would not
	// know where to reach the service.
	ErrNoPublicURL = errors.New("PUBLIC_URL_MISSING")
	// ErrNetworkOff is returned when making a code while the network listener is off.
	ErrNetworkOff = errors.New("NETWORK_OFF")
	// ErrTooMany is returned when making a code while MaxPending codes are pending.
	ErrTooMany = errors.New("TOO_MANY_PAIRINGS")
	// ErrInvalidArgument is returned for a request that is not valid; its text says what.
	ErrInvalidArgument = errors.New("INVALID_ARGUMENT")
)

// Pairing keeps the pairing codes in the memory of the service, and pairs the key of a person
// with one. A code serves once, expires Lifetime after it is made, and is burnt after
// MaxWrongProofs wrong proofs; once no longer pending, it stays readable for Readable, then is
// forgotten.
type Pairing interface {
	// Create makes a pending code for a new person, whose name no user goes by and no pending code
	// takes (user.ErrNameTaken), for an existing one (user.ErrNotFound), or, without a target, for a
	// new person Pair names. ErrInvalidArgument for a name ValidName refuses, ErrTooMany while
	// MaxPending codes are pending, ErrNoPublicURL without the public address, ErrNetworkOff while
	// the network listener is off.
	Create(ctx context.Context, req *hubloov1.CreatePairingRequest) (*hubloov1.CreatePairingResponse, error)
	// Get returns where a code stands, or ErrNotFound for one unknown or forgotten.
	Get(ctx context.Context, codeID string) (*hubloov1.Pairing, error)
	// Cancel cancels a pending code: ErrNotFound for one unknown or forgotten, ErrNotPending for one
	// no longer pending.
	Cancel(ctx context.Context, codeID string) error
	// CancelUser cancels the pending codes that give a key to the user, as the user is removed.
	CancelUser(ctx context.Context, userID string) error
	// Pending tells whether a code is pending: only then does the network serve POST /v1/pair, and
	// the mtls handshake let in a client whose key is unknown.
	Pending() bool
	// Pair checks the proof of req and, when peer certifies a key, that it is the key paired:
	// until both hold, it answers ErrRefused and the code stays as it was, but for the wrong proofs
	// it counts. A valid proof consumes the code, whatever follows: Pair then reads the key,
	// creates the person or finds them, registers the key and answers the person and the machine.
	// A key the person holds already changes nothing. A code without a name gives a key a person
	// holds already back to that person, creating nobody, and otherwise creates a person named
	// by NameOf after the display name of req. After a valid proof: ErrInvalidArgument for a
	// public key that is not a P-256 one, user.ErrKeyExists for a key another person holds or one
	// revoked, ErrRefused for a person removed since the code was made.
	Pair(ctx context.Context, req *hubloov1.PairRequest, peer transport.Peer) (*hubloov1.PairResponse, error)
}

// Proof returns the proof of a pairing the app sends: the HMAC-SHA256 by the secret of the code of
// "hubloo-pair-v1" ‖ codeID ‖ serverKeyID ‖ personKeyID.
func Proof(secret []byte, codeID, serverKeyID, personKeyID string) []byte {
	mac := hmac.New(sha256.New, secret)
	for _, part := range []string{proofContext, codeID, serverKeyID, personKeyID} {
		mac.Write([]byte(part))
	}
	return mac.Sum(nil)
}

// EncodeCode returns the text of a code: CodePrefix then the base64url, without padding, of code.
func EncodeCode(code *hubloov1.PairingCode) (string, error) {
	data, err := proto.MarshalOptions{Deterministic: true}.Marshal(code)
	if err != nil {
		return "", fmt.Errorf("encode a pairing code: %w", err)
	}
	return CodePrefix + base64.RawURLEncoding.EncodeToString(data), nil
}

// DecodeCode reads the text of a code EncodeCode wrote.
func DecodeCode(text string) (*hubloov1.PairingCode, error) {
	encoded, ok := strings.CutPrefix(text, CodePrefix)
	if !ok {
		return nil, fmt.Errorf("%w: a pairing code starts with %s", ErrInvalidArgument, CodePrefix)
	}
	data, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return nil, fmt.Errorf("%w: the pairing code is not base64url", ErrInvalidArgument)
	}
	code := &hubloov1.PairingCode{}
	if err := proto.Unmarshal(data, code); err != nil {
		return nil, fmt.Errorf("%w: the pairing code is not a PairingCode", ErrInvalidArgument)
	}
	return code, nil
}

// ValidName tells whether name may name a person: 1 to MaxNameLength characters among lowercase
// letters, digits, '-', '_' and '.', the first neither '-' nor '.', so that the commands that take
// a name never read it as a flag or a path.
func ValidName(name string) bool {
	if name == "" || len(name) > MaxNameLength || name[0] == '-' || name[0] == '.' {
		return false
	}
	for _, r := range name {
		if !nameRune(r) {
			return false
		}
	}
	return true
}

// nameRune tells whether a name may hold r.
func nameRune(r rune) bool {
	return (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' || r == '_' || r == '.'
}

// nameMarks are the characters a name derived from a display name neither starts nor ends with.
const nameMarks = "-_."

// NameOf returns the name of a new person whose app goes by displayName: the display name in its
// compatibility form without its accents (Ｍａｘ, ﬁ and Hélène give max, fi and helene),
// lowercased, each run of spaces inside it a '-', without anything else ValidName refuses, nor
// '-', '_' or '.' at either end, cut to MaxNameLength; or FallbackName when nothing is left, or
// when that is the name of the default user. Among the names taken, it takes the first free of
// that name, then that name followed by -2, -3…, cut to leave room for the suffix.
func NameOf(displayName string, taken map[string]bool) string {
	base := baseName(displayName)
	name := base
	for n := 2; taken[name]; n++ {
		suffix := "-" + strconv.Itoa(n)
		name = strings.TrimRight(base[:min(len(base), MaxNameLength-len(suffix))], nameMarks) + suffix
	}
	return name
}

// baseName is displayName reduced to a name, before it is made unique.
func baseName(displayName string) string {
	// The compatibility form spells out the letters of other widths, ligatures and numerals, and
	// takes the accents apart from their letters, which keep their place in the name.
	folded, _, err := transform.String(transform.Chain(norm.NFKD, runes.Remove(runes.In(unicode.Mn))), displayName)
	if err != nil {
		folded = displayName
	}
	var b strings.Builder
	space := false
	for _, r := range strings.ToLower(strings.TrimSpace(folded)) {
		switch {
		case unicode.IsSpace(r):
			space = true
		case nameRune(r):
			if space && b.Len() > 0 {
				b.WriteByte('-')
			}
			space = false
			b.WriteRune(r)
		}
	}
	name := strings.Trim(b.String(), nameMarks)
	name = strings.Trim(name[:min(len(name), MaxNameLength)], nameMarks)
	// The default user goes by its name on every machine: nobody else is named after it.
	if name == "" || name == user.DefaultName {
		return FallbackName
	}
	return name
}
