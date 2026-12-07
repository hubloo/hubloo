package card

import (
	"fmt"
	"net/url"
	"strings"

	"github.com/hubloo/hubloo/internal/agenttools"
	hubloov1 "github.com/hubloo/hubloo/internal/gen/hubloo/v1"
	"github.com/hubloo/hubloo/pkg/kit/text"
)

const (
	// MaxLinkLabelLength is the most characters the label of a link holds.
	MaxLinkLabelLength = 80
	// MaxLinkURLLength is the most characters the address of a link holds.
	MaxLinkURLLength = 2000
)

// Required is the helper every element checks a required text of its input with: it returns value
// trimmed, and refuses it empty or longer than maxLength characters. The error wraps
// agenttools.ErrInvalidInput and names field, for the agent to fix its call.
func Required(field, value string, maxLength int) (string, error) {
	trimmed := strings.TrimSpace(value)
	switch {
	case trimmed == "":
		return "", Invalid("the %s is empty", field)
	case !text.Fits(trimmed, maxLength):
		return "", Invalid("the %s has more than %d characters", field, maxLength)
	}
	return trimmed, nil
}

// Invalid is the helper every element reports an input it refuses with: an error wrapping
// agenttools.ErrInvalidInput, whose text the agent reads to fix its call.
func Invalid(format string, args ...any) error {
	return fmt.Errorf("%w: %s", agenttools.ErrInvalidInput, fmt.Sprintf(format, args...))
}

// Link is the helper every element makes the link of a card with. Its address opens only over http
// or https, with a host and no user information, so that a card never carries a link to a script,
// a local file or a disguised host; its label is required. The errors wrap agenttools.ErrInvalidInput.
func Link(label, address string) (*hubloov1.CardLink, error) {
	label, err := Required("link label", label, MaxLinkLabelLength)
	if err != nil {
		return nil, err
	}
	if !text.Fits(address, MaxLinkURLLength) {
		return nil, Invalid("a link address has more than %d characters", MaxLinkURLLength)
	}
	u, err := url.Parse(address)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Host == "" || u.User != nil {
		return nil, Invalid("the link address %q is not an http or https address without user information", address)
	}
	return &hubloov1.CardLink{Label: label, Url: address}, nil
}
