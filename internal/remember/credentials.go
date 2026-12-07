package remember

import (
	"context"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"slices"
	"sync"
	"time"
)

// DefaultGiveTimeout bounds a run of remember credentials, which waits for the server of the user.
const DefaultGiveTimeout = 30 * time.Second

// The variables of the settings of a session that hold the credentials of Claude Code it runs with.
const (
	// APIKeyVariable is the key of the API the session calls the model with.
	APIKeyVariable = "ANTHROPIC_API_KEY" //nolint:gosec // the name of a variable, no credential
	// BaseURLVariable is the address of the API the key is for; unset for the default one.
	BaseURLVariable = "ANTHROPIC_BASE_URL"
)

// givenInfo is the info the key of the HMACs of the credentials given is derived with from the key
// of the service.
const givenInfo = "hubloo-remember-credentials-v1"

// refusalCodes are the codes of remember for credentials refused whatever the time: they are given
// again only once they, or remember, change.
var refusalCodes = []string{"BASE_URL_REFUSED", "BASE_URL_IN_CLEAR", "EMPTY_KEY"}

// Credentials are the credentials of Claude Code a user gives the server of their Remember, which
// calls a model with them for the work it does for that user. The key is never logged, stored in
// clear nor put on a command line.
type Credentials struct {
	// APIKey is the key of the API; empty for none, which takes the credentials of the user back.
	APIKey string
	// BaseURL is the address of the API the key is for; empty for the default one.
	BaseURL string
}

// CredentialsOf returns the credentials of Claude Code the variables of a session hold: none,
// without an API key, whatever the address.
func CredentialsOf(env map[string]string) Credentials {
	if env[APIKeyVariable] == "" {
		return Credentials{}
	}
	return Credentials{APIKey: env[APIKeyVariable], BaseURL: env[BaseURLVariable]}
}

// String tells what the credentials hold, never their values: the address may carry a token too.
func (c Credentials) String() string {
	switch {
	case c.APIKey == "":
		return "no credentials"
	case c.BaseURL == "":
		return "an API key"
	default:
		return "an API key and a base URL"
	}
}

// GoString is String, for %#v.
func (c Credentials) GoString() string { return c.String() }

// SetCredentials runs remember credentials set claude-code for userID, the key on its input, and
// tells whether the server holds other credentials since.
func (c *cli) SetCredentials(ctx context.Context, userID string, creds Credentials) (bool, error) {
	args := []string{"credentials", "set", "claude-code", "--json"}
	if creds.BaseURL != "" {
		args = append(args, "--base-url", creds.BaseURL)
	}
	out, err := c.Run(ctx, userID, Command{Args: args, Stdin: []byte(creds.APIKey + "\n")})
	if err != nil {
		return false, err
	}
	var answer struct {
		Changed bool `json:"changed"`
	}
	// remember exited 0: it gave them, whether it says so in a form this package reads or not.
	_ = json.Unmarshal(out, &answer)
	return answer.Changed, nil
}

// RemoveCredentials runs remember credentials remove claude-code for userID: the server works for
// the user with its own credentials again.
func (c *cli) RemoveCredentials(ctx context.Context, userID string) error {
	_, err := c.Run(ctx, userID, Command{Args: []string{"credentials", "remove", "claude-code"}})
	return err
}

// gifts remembers, per user, what the service last gave their remember: an HMAC of it under a key
// derived from the key of the service, so that the credentials of a user never stay in its memory
// nor can be guessed from what it keeps.
type gifts struct {
	mu sync.Mutex
	// key is the key of the HMACs, derived once; nil before.
	key []byte
	// given is what was last given, by user.
	given map[string]gift
	// users hold one gift at a time per user, so that sessions starting together give once.
	users map[string]*sync.Mutex
}

// gift is what the service last gave the remember of a user, or kept from it for good.
type gift struct {
	// mac is the HMAC of the credentials and of the account they went to.
	mac []byte
	// refusedBy is the remember that refused them whatever the time, as one too old to take
	// them, which another one is asked again; nil for credentials given or kept back.
	refusedBy *program
}

// covers tells whether g stands for the credentials of mac given through exe.
func (g gift) covers(mac []byte, exe program) bool {
	return hmac.Equal(g.mac, mac) && (g.refusedBy == nil || *g.refusedBy == exe)
}

// give gives creds to the remember exe of userID, joined to acct, behind the start of a session,
// unless they are what was last given: set when they hold a key, removed otherwise. A failure is
// logged by its code alone; the next start gives them again, unless remember refused them whatever
// the time.
func (p *plugger) give(userID string, acct account, exe program, creds Credentials) {
	log := p.log.With().Str("user_id", userID).Logger()
	mac, err := p.mac(userID, acct, creds)
	if err != nil {
		log.Warn().Str("code", "SERVICE_KEY_UNAVAILABLE").Msg("give the credentials of the sessions to remember")
		return
	}
	p.gifts.mu.Lock()
	if p.gifts.given[userID].covers(mac, exe) {
		p.gifts.mu.Unlock()
		return
	}
	if code := unsafeBaseURL(creds.BaseURL); code != "" {
		p.gifts.given[userID] = gift{mac: mac}
		p.gifts.mu.Unlock()
		log.Warn().Str("code", code).
			Msg("the credentials of the sessions are kept from remember: their base URL would sit on a command line")
		return
	}
	user := p.gifts.users[userID]
	if user == nil {
		user = &sync.Mutex{}
		p.gifts.users[userID] = user
	}
	p.gifts.mu.Unlock()
	p.background(func(ctx context.Context) {
		user.Lock()
		defer user.Unlock()
		p.gifts.mu.Lock()
		unchanged := p.gifts.given[userID].covers(mac, exe)
		p.gifts.mu.Unlock()
		if unchanged {
			return
		}
		ctx, cancel := context.WithTimeout(ctx, p.options.GiveTimeout)
		defer cancel()
		var err error
		if creds.APIKey == "" {
			if err = p.cli.RemoveCredentials(ctx, userID); err != nil {
				log.Warn().Str("code", codeOf(err)).Msg("take the credentials of the sessions back from remember")
			}
		} else {
			var changed bool
			if changed, err = p.cli.SetCredentials(ctx, userID, creds); err != nil {
				log.Warn().Str("code", codeOf(err)).Msg("give the credentials of the sessions to remember")
			} else {
				log.Debug().Bool("changed", changed).Msg("gave the credentials of the sessions to remember")
			}
		}
		given := gift{mac: mac}
		switch {
		case refusedForGood(err):
			given.refusedBy = &exe
		case err != nil:
			return
		}
		p.gifts.mu.Lock()
		p.gifts.given[userID] = given
		p.gifts.mu.Unlock()
	})
}

// refusedForGood tells whether err is remember refusing the credentials whatever the time: too old
// to take them, or saying they cannot be.
func refusedForGood(err error) bool {
	runErr, ok := errors.AsType[*RunError](err)
	return ok && (runErr.Outdated || slices.ContainsFunc(refusalCodes, runErr.Has))
}

// unsafeBaseURL returns the code of why baseURL is kept off the command line of remember, which
// any process of the machine may read: its user info, or its query, may carry a secret. Empty when
// it may go there.
func unsafeBaseURL(baseURL string) string {
	if baseURL == "" {
		return ""
	}
	u, err := url.Parse(baseURL)
	switch {
	case err != nil:
		return "BASE_URL_INVALID"
	case u.User != nil:
		return "BASE_URL_WITH_USER_INFO"
	case u.RawQuery != "" || u.ForceQuery:
		return "BASE_URL_WITH_QUERY"
	}
	return ""
}

// mac is the HMAC of creds given to the remember of userID joined to acct, each field prefixed with
// its length so that no two of them read the same.
func (p *plugger) mac(userID string, acct account, creds Credentials) ([]byte, error) {
	p.gifts.mu.Lock()
	key := p.gifts.key
	p.gifts.mu.Unlock()
	if key == nil {
		serviceKey, err := p.keys.Key(p.ctx)
		if err != nil {
			return nil, fmt.Errorf("read the key of the service: %w", err)
		}
		if key, err = hkdf.Key(sha256.New, serviceKey, nil, givenInfo, sha256.Size); err != nil {
			return nil, fmt.Errorf("derive the key of the credentials given: %w", err)
		}
		p.gifts.mu.Lock()
		p.gifts.key = key
		p.gifts.mu.Unlock()
	}
	h := hmac.New(sha256.New, key)
	for _, field := range []string{userID, acct.server, acct.person, creds.APIKey, creds.BaseURL} {
		_ = binary.Write(h, binary.BigEndian, uint64(len(field)))
		h.Write([]byte(field))
	}
	return h.Sum(nil), nil
}

// codeOf returns the stable code of a failure of remember, never its text: what remember prints
// may quote what it was given.
func codeOf(err error) string {
	switch {
	case errors.Is(err, context.DeadlineExceeded):
		return "DEADLINE_EXCEEDED"
	case errors.Is(err, context.Canceled):
		return "CANCELED"
	}
	for _, known := range []error{ErrNotFound, errNoStatus, errNoPlug} {
		if errors.Is(err, known) {
			return known.Error()
		}
	}
	runErr, ok := errors.AsType[*RunError](err)
	switch {
	case ok && runErr.Outdated:
		return "REMEMBER_OUTDATED"
	case ok && len(runErr.Codes) > 0:
		return runErr.Codes[0]
	}
	return "REMEMBER_FAILED"
}
