package web

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"time"

	"freelab/internal/notes"
)

// APIClient talks to one or more API instances over the VPC's private network.
//
// With several API URLs it spreads requests round robin and fails over to the
// next instance when one is down. That's client-side load balancing; an
// internal ALB would do the same server-side, but it isn't free (see docs).
type APIClient struct {
	BaseURLs []string
	HTTP     *http.Client

	next atomic.Uint64
}

// APIStatusError is a 4xx answer from the API, such as a validation failure.
type APIStatusError struct {
	StatusCode int
	Message    string
}

func (e *APIStatusError) Error() string {
	return fmt.Sprintf("api returned %d: %s", e.StatusCode, e.Message)
}

// VersionInfo is the API's /version answer.
type VersionInfo struct {
	Version  string `json:"version"`
	Instance string `json:"instance"`
}

func (c *APIClient) httpClient() *http.Client {
	if c.HTTP != nil {
		return c.HTTP
	}
	return &http.Client{Timeout: 3 * time.Second}
}

// do sends a request to the next API instance, failing over on errors.
// Only idempotent requests (GET, DELETE) fail over on a 5xx; a retried POST
// could create a duplicate note. Production clients solve that with
// idempotency keys.
func (c *APIClient) do(ctx context.Context, method, path string, body []byte, out any) (string, error) {
	n := len(c.BaseURLs)
	if n == 0 {
		return "", errors.New("no API URLs configured")
	}
	idempotent := method == http.MethodGet || method == http.MethodDelete
	start := int(c.next.Add(1) - 1)

	var lastErr error
	for i := 0; i < n; i++ {
		base := strings.TrimRight(c.BaseURLs[(start+i)%n], "/")
		var reader io.Reader
		if body != nil {
			reader = bytes.NewReader(body)
		}
		req, err := http.NewRequestWithContext(ctx, method, base+path, reader)
		if err != nil {
			return "", err
		}
		if body != nil {
			req.Header.Set("Content-Type", "application/json")
		}
		resp, err := c.httpClient().Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		data, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
		resp.Body.Close()
		servedBy := resp.Header.Get("X-Served-By")

		if resp.StatusCode >= 500 {
			lastErr = fmt.Errorf("%s answered %d", base, resp.StatusCode)
			if idempotent {
				continue
			}
			return servedBy, lastErr
		}
		if resp.StatusCode >= 400 {
			var e struct {
				Error string `json:"error"`
			}
			_ = json.Unmarshal(data, &e)
			return servedBy, &APIStatusError{StatusCode: resp.StatusCode, Message: e.Error}
		}
		if out != nil && len(data) > 0 {
			if err := json.Unmarshal(data, out); err != nil {
				return servedBy, fmt.Errorf("decode api response: %w", err)
			}
		}
		return servedBy, nil
	}
	return "", fmt.Errorf("all %d API instance(s) failed, last error: %w", n, lastErr)
}

// ListNotes returns all notes and the ID of the API instance that answered.
func (c *APIClient) ListNotes(ctx context.Context) ([]notes.Note, string, error) {
	var out struct {
		Notes []notes.Note `json:"notes"`
	}
	servedBy, err := c.do(ctx, http.MethodGet, "/api/notes", nil, &out)
	return out.Notes, servedBy, err
}

// CreateNote creates a note.
func (c *APIClient) CreateNote(ctx context.Context, text string) error {
	body, _ := json.Marshal(map[string]string{"text": text})
	_, err := c.do(ctx, http.MethodPost, "/api/notes", body, nil)
	return err
}

// DeleteNote deletes a note.
func (c *APIClient) DeleteNote(ctx context.Context, id string) error {
	_, err := c.do(ctx, http.MethodDelete, "/api/notes/"+url.PathEscape(id), nil, nil)
	return err
}

// Version returns the API's version and instance.
func (c *APIClient) Version(ctx context.Context) (VersionInfo, error) {
	var v VersionInfo
	_, err := c.do(ctx, http.MethodGet, "/version", nil, &v)
	return v, err
}
