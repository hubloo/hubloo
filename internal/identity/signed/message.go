package signed

import (
	"crypto/sha256"
	"encoding/base64"
	"net/http"
	"regexp"
	"strconv"
	"strings"

	"github.com/hubloo/hubloo/pkg/kit/p256"
)

const (
	// Label is the label of the signature of a request in Signature-Input and Signature.
	Label = "hubloo"
	// Algorithm is the algorithm of the signature.
	Algorithm = "ecdsa-p256-sha256"
	// Components is the list of the components every signature covers, in their order.
	Components = `("@method" "@path" "@query" "hubloo-machine" "content-digest")`
	// minNonce and maxNonce bound the bytes of a nonce: 16 random bytes or more, and no more than
	// a nonce needs, since the service remembers each.
	minNonce, maxNonce = 16, 64
)

// parameters are the parameters of a signature, exactly these and in this order.
var parameters = regexp.MustCompile(`^;created=([0-9]{1,12});nonce="([A-Za-z0-9_-]+)";keyid="([A-Za-z0-9_-]+)";alg="([^"]*)"$`)

// signature is the signature of a request, as Signature-Input and Signature carry it.
type signature struct {
	// params is the value of the signature in Signature-Input, its list of components and its
	// parameters, as the line @signature-params of the signature base gives it.
	params    string
	created   int64
	nonce     string
	keyID     string
	signature []byte
}

// parseSignature reads the signature labelled Label of h, refusing one that strays from the
// profile: other components, other parameters, or the same in another order.
func parseSignature(h http.Header) (signature, error) {
	input, ok := only(h.Values("Signature-Input"), Label)
	if !ok {
		return signature{}, refusedError("the signature input is not one signature labelled " + Label)
	}
	raw, ok := only(h.Values("Signature"), Label)
	if !ok {
		return signature{}, refusedError("the signature is not one signature labelled " + Label)
	}
	covered, params, found := strings.Cut(input, ")")
	if !found || covered+")" != Components {
		return signature{}, refusedError("the signature does not cover the components of the profile, in their order")
	}
	match := parameters.FindStringSubmatch(params)
	if match == nil {
		return signature{}, refusedError("the parameters of the signature are not those of the profile, in their order")
	}
	if match[4] != Algorithm {
		return signature{}, refusedError("the signature is not " + Algorithm)
	}
	sig := signature{params: input, nonce: match[2], keyID: match[3]}
	sig.created, _ = strconv.ParseInt(match[1], 10, 64) // twelve digits at most parse
	nonce, err := base64.RawURLEncoding.DecodeString(sig.nonce)
	if err != nil || len(nonce) < minNonce || len(nonce) > maxNonce {
		return signature{}, refusedError("the nonce is not 16 to 64 bytes in base64url")
	}
	if id, err := base64.RawURLEncoding.DecodeString(sig.keyID); err != nil || len(id) != sha256.Size {
		return signature{}, refusedError("the key id is not a key id")
	}
	if len(raw) < 2 || raw[0] != ':' || raw[len(raw)-1] != ':' {
		return signature{}, refusedError("the signature is not a byte sequence")
	}
	decoded, err := base64.StdEncoding.DecodeString(raw[1 : len(raw)-1])
	if err != nil || len(decoded) != p256.SignatureSize {
		return signature{}, refusedError("the signature is not 64 bytes in base64")
	}
	sig.signature = decoded
	return sig, nil
}

// only returns the value of the one member of a dictionary field (RFC 8941) whose lines are lines,
// when it is named key; ok is false when the field is missing, names another, or holds more than
// one: a second signature is refused, whatever its label.
func only(lines []string, key string) (value string, ok bool) {
	var all []string
	for _, line := range lines {
		all = append(all, members(line)...)
	}
	if len(all) != 1 {
		return "", false
	}
	name, value, hasValue := strings.Cut(all[0], "=")
	return value, hasValue && name == key
}

// members splits a line of a dictionary field into its members, trimmed, at the commas outside a
// string and an inner list.
func members(line string) []string {
	var (
		out      []string
		start    int
		inString bool
		escaped  bool
		depth    int
	)
	for i := range len(line) {
		c := line[i]
		switch {
		case inString && escaped:
			escaped = false
		case inString && c == '\\':
			escaped = true
		case c == '"':
			inString = !inString
		case inString:
		case c == '(':
			depth++
		case c == ')':
			depth--
		case c == ',' && depth == 0:
			out = append(out, strings.Trim(line[start:i], " \t"))
			start = i + 1
		}
	}
	return append(out, strings.Trim(line[start:], " \t"))
}

// signatureBase returns the signature base of r (RFC 9421, section 2.5): one line per component of
// the profile, then the line of the parameters. The path and the query are those sent, their
// percent-encoding kept.
func signatureBase(r *http.Request, machineID, digest, params string) string {
	path := r.URL.EscapedPath()
	if path == "" {
		path = "/"
	}
	var b strings.Builder
	b.WriteString(`"@method": ` + r.Method + "\n")
	b.WriteString(`"@path": ` + path + "\n")
	b.WriteString(`"@query": ?` + r.URL.RawQuery + "\n")
	b.WriteString(`"hubloo-machine": ` + machineID + "\n")
	b.WriteString(`"content-digest": ` + digest + "\n")
	b.WriteString(`"@signature-params": ` + params)
	return b.String()
}
