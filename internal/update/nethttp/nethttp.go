// Package nethttp downloads the feed and the archives of the updates over HTTP, with net/http.
package nethttp

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"time"

	"github.com/hubloo/hubloo/internal/update"
)

// timeout bounds a download, the largest archive included.
const timeout = 15 * time.Minute

// ErrTooLarge is returned for a body past its limit.
var ErrTooLarge = errors.New("TOO_LARGE")

type downloader struct {
	client *http.Client
}

// New returns the Downloader of the default HTTP client of the system, its proxies included.
func New() update.Downloader {
	return NewWith(&http.Client{Timeout: timeout})
}

// NewWith returns the Downloader that downloads with client.
func NewWith(client *http.Client) update.Downloader {
	return &downloader{client: client}
}

func (d *downloader) Download(ctx context.Context, url string, w io.Writer, limit int64) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return fmt.Errorf("prepare the request of %s: %w", url, err)
	}
	// A cache in front of the bucket would otherwise serve an older feed.
	req.Header.Set("Cache-Control", "no-cache")
	resp, err := d.client.Do(req)
	if err != nil {
		return fmt.Errorf("download %s: %w", url, err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("download %s: the server answered %s", url, resp.Status)
	}
	n, err := io.Copy(w, io.LimitReader(resp.Body, limit+1))
	if err != nil {
		return fmt.Errorf("download %s: %w", url, err)
	}
	if n > limit {
		return fmt.Errorf("download %s: more than %d bytes: %w", url, limit, ErrTooLarge)
	}
	return nil
}
