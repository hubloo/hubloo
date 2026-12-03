package appcast_test

import (
	"context"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/hubloo/hubloo/internal/update"
	"github.com/hubloo/hubloo/internal/update/appcast"
	"github.com/hubloo/hubloo/internal/update/eddsa"
)

const url = "https://updates.example.com/service-appcast.xml"

// feedOf is a feed as scripts/release-appcast.sh writes it, items inside.
func feedOf(items string) string {
	return `<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Hubloo</title>
    <link>https://github.com/hubloo/hubloo/releases</link>` + items + `
  </channel>
</rss>
`
}

const item = `
    <item>
      <title>1.5.0</title>
      <pubDate>Thu, 03 Dec 2026 10:00:00 +0000</pubDate>
      <sparkle:version>1.5.0</sparkle:version>
      <sparkle:shortVersionString>1.5.0</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown"><![CDATA[### release
- feat: a change that ends a CDATA section ]]]]><![CDATA[>]]></description>
      <enclosure url="https://updates.example.com/hubloo-service-1.5.0.zip" length="31337" type="application/octet-stream" sparkle:edSignature="c2lnbmF0dXJl"/>
    </item>`

type key struct {
	public  string
	private ed25519.PrivateKey
}

func newKey(t *testing.T) key {
	t.Helper()
	public, private, err := ed25519.GenerateKey(rand.Reader)
	require.NoError(t, err)
	return key{public: base64.StdEncoding.EncodeToString(public), private: private}
}

// signed appends to body the signature sign_update appends to a feed.
func (k key) signed(body string) string {
	signature := base64.StdEncoding.EncodeToString(ed25519.Sign(k.private, []byte(body)))
	return body + fmt.Sprintf("<!-- sparkle-signatures:\nedSignature: %s\nlength: %d\n-->\n", signature, len(body))
}

// served serves body at url.
type served struct {
	body string
	err  error
}

func (s served) Download(_ context.Context, at string, w io.Writer, limit int64) error {
	if s.err != nil {
		return s.err
	}
	if at != url || int64(len(s.body)) > limit {
		return errors.New("unexpected request")
	}
	_, err := io.WriteString(w, s.body)
	return err
}

func feed(t *testing.T, k key, body string) update.Feed {
	t.Helper()
	verifier, err := eddsa.New(k.public)
	require.NoError(t, err)
	return appcast.New(url, served{body: body}, verifier)
}

func TestReleasesReadsTheItemsOfASignedFeed(t *testing.T) {
	k := newKey(t)
	second := strings.ReplaceAll(item, "1.5.0", "1.4.0")

	releases, err := feed(t, k, k.signed(feedOf(item+second))).Releases(t.Context())

	require.NoError(t, err)
	assert.Equal(t, []update.Release{
		{Version: "1.5.0", URL: "https://updates.example.com/hubloo-service-1.5.0.zip", Length: 31337, Signature: "c2lnbmF0dXJl"},
		{Version: "1.4.0", URL: "https://updates.example.com/hubloo-service-1.4.0.zip", Length: 31337, Signature: "c2lnbmF0dXJl"},
	}, releases)
}

func TestReleasesOfAnEmptyFeed(t *testing.T) {
	k := newKey(t)

	releases, err := feed(t, k, k.signed(feedOf(""))).Releases(t.Context())

	require.NoError(t, err)
	assert.Empty(t, releases)
}

func TestReleasesRefusesAFeedNotSignedWithTheKey(t *testing.T) {
	k := newKey(t)
	body := feedOf(item)
	signed := k.signed(body)
	for name, tc := range map[string]struct {
		feed string
		want error
	}{
		"unsigned":       {feed: body, want: update.ErrBadFeed},
		"another key":    {feed: newKey(t).signed(body), want: update.ErrBadSignature},
		"changed":        {feed: strings.Replace(signed, "1.5.0.zip", "1.5.1.zip", 1), want: update.ErrBadSignature},
		"appended item":  {feed: strings.Replace(signed, "<!-- sparkle", item+"<!-- sparkle", 1), want: update.ErrBadFeed},
		"after the mark": {feed: signed + "<rss/>", want: update.ErrBadFeed},
		"unclosed":       {feed: strings.TrimSuffix(signed, "-->\n"), want: update.ErrBadFeed},
		"no length":      {feed: strings.Replace(signed, "length: ", "size: ", 1), want: update.ErrBadFeed},
		"bad length":     {feed: strings.Replace(signed, "length: ", "length: x", 1), want: update.ErrBadFeed},
		"long length":    {feed: strings.Replace(signed, "length: ", "length: 9", 1), want: update.ErrBadFeed},
		"no signature":   {feed: strings.Replace(signed, "edSignature: ", "signature: ", 1), want: update.ErrBadFeed},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := feed(t, k, tc.feed).Releases(t.Context())

			require.ErrorIs(t, err, tc.want)
		})
	}
}

func TestReleasesRefusesASignedFeedItCannotRead(t *testing.T) {
	k := newKey(t)
	for name, body := range map[string]string{
		"not xml":         "<rss><channel>",
		"no archive":      feedOf(strings.Replace(item, `url="https://updates.example.com/hubloo-service-1.5.0.zip"`, "", 1)),
		"no length":       feedOf(strings.Replace(item, `length="31337"`, `length="many"`, 1)),
		"no signature":    feedOf(strings.Replace(item, `sparkle:edSignature="c2lnbmF0dXJl"`, "", 1)),
		"no version":      feedOf(strings.Replace(item, "<sparkle:version>1.5.0</sparkle:version>", "", 1)),
		"outside sparkle": feedOf(strings.Replace(item, "sparkle:edSignature=", "edSignature=", 1)),
	} {
		t.Run(name, func(t *testing.T) {
			_, err := feed(t, k, k.signed(body)).Releases(t.Context())

			require.ErrorIs(t, err, update.ErrBadFeed)
		})
	}
}

func TestReleasesFailsWhenTheFeedCannotBeDownloaded(t *testing.T) {
	verifier, err := eddsa.New(newKey(t).public)
	require.NoError(t, err)

	_, err = appcast.New(url, served{err: errors.New("offline")}, verifier).Releases(t.Context())

	require.ErrorContains(t, err, "read the feed "+url+": offline")
}
