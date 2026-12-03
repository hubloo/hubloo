// Package appcast reads the feed of the archives of the service, a Sparkle appcast as
// scripts/release-appcast.sh writes it: its items, and the EdDSA signature sign_update appends
// to it.
package appcast

import (
	"bytes"
	"context"
	"encoding/xml"
	"fmt"
	"strconv"
	"strings"

	"github.com/hubloo/hubloo/internal/update"
)

// maxFeedSize bounds a feed.
const maxFeedSize = 1 << 20

// signaturesMark opens the comment sign_update appends to a feed: the signature, then the length
// of what it signs, each on a line of its own.
const signaturesMark = "<!-- sparkle-signatures:"

type rss struct {
	Items []item `xml:"channel>item"`
}

// item is a release; its version and the signature of its archive are elements and attributes of
// the namespace of Sparkle.
type item struct {
	Version   string    `xml:"http://www.andymatuschak.org/xml-namespaces/sparkle version"`
	Enclosure enclosure `xml:"enclosure"`
}

type enclosure struct {
	URL       string `xml:"url,attr"`
	Length    string `xml:"length,attr"`
	Signature string `xml:"http://www.andymatuschak.org/xml-namespaces/sparkle edSignature,attr"`
}

type feed struct {
	url        string
	downloader update.Downloader
	signatures update.SignatureVerifier
}

// New returns the Feed at url, downloaded with downloader and read only once signatures accepts
// its signature.
func New(url string, downloader update.Downloader, signatures update.SignatureVerifier) update.Feed {
	return &feed{url: url, downloader: downloader, signatures: signatures}
}

func (f *feed) Releases(ctx context.Context) ([]update.Release, error) {
	var body bytes.Buffer
	if err := f.downloader.Download(ctx, f.url, &body, maxFeedSize); err != nil {
		return nil, fmt.Errorf("read the feed %s: %w", f.url, err)
	}
	signed, signature, err := split(body.Bytes())
	if err != nil {
		return nil, fmt.Errorf("the feed %s: %w", f.url, err)
	}
	if err := f.signatures.Verify(signed, signature); err != nil {
		return nil, fmt.Errorf("the feed %s is not signed with the key of this build: %w", f.url, err)
	}
	var doc rss
	if err := xml.Unmarshal(signed, &doc); err != nil {
		return nil, fmt.Errorf("parse the feed %s: %w: %w", f.url, err, update.ErrBadFeed)
	}
	releases := make([]update.Release, 0, len(doc.Items))
	for _, it := range doc.Items {
		length, err := strconv.ParseInt(it.Enclosure.Length, 10, 64)
		if err != nil || it.Version == "" || it.Enclosure.URL == "" || it.Enclosure.Signature == "" {
			return nil, fmt.Errorf("the feed %s offers %q without an archive, its length or its signature: %w",
				f.url, it.Version, update.ErrBadFeed)
		}
		releases = append(releases, update.Release{
			Version: it.Version, URL: it.Enclosure.URL, Length: length, Signature: it.Enclosure.Signature,
		})
	}
	return releases, nil
}

// split returns what the signature of the feed signs, and that signature: the comment of the
// signatures must follow what it signs, with nothing but blanks around it.
func split(feed []byte) ([]byte, string, error) {
	at := bytes.LastIndex(feed, []byte(signaturesMark))
	if at < 0 {
		return nil, "", fmt.Errorf("no signature: %w", update.ErrBadFeed)
	}
	comment, rest, closed := strings.Cut(string(feed[at+len(signaturesMark):]), "-->")
	if !closed || strings.TrimSpace(rest) != "" {
		return nil, "", fmt.Errorf("a malformed signature: %w", update.ErrBadFeed)
	}
	var (
		signature string
		length    = -1
	)
	for line := range strings.Lines(comment) {
		name, value, ok := strings.Cut(strings.TrimSpace(line), ": ")
		switch {
		case !ok:
		case name == "edSignature":
			signature = value
		case name == "length":
			n, err := strconv.Atoi(value)
			if err != nil {
				return nil, "", fmt.Errorf("a malformed length of the signature: %w", update.ErrBadFeed)
			}
			length = n
		}
	}
	if signature == "" || length < 0 || length > at || strings.TrimSpace(string(feed[length:at])) != "" {
		return nil, "", fmt.Errorf("a signature that does not cover the feed: %w", update.ErrBadFeed)
	}
	return feed[:length], signature, nil
}
