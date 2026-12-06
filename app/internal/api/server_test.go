package api

import (
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"freelab/internal/notes"
)

func newTestServer() *httptest.Server {
	s := &Server{
		Store:    notes.NewMemoryStore(),
		Logger:   slog.New(slog.NewTextHandler(io.Discard, nil)),
		Instance: "i-test",
	}
	return httptest.NewServer(s.Handler())
}

func TestCreateListDelete(t *testing.T) {
	srv := newTestServer()
	defer srv.Close()

	resp, err := http.Post(srv.URL+"/api/notes", "application/json", strings.NewReader(`{"text":"hello"}`))
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create status = %d", resp.StatusCode)
	}
	if resp.Header.Get("X-Served-By") != "i-test" {
		t.Fatal("missing X-Served-By header")
	}
	var created notes.Note
	_ = json.NewDecoder(resp.Body).Decode(&created)
	resp.Body.Close()

	resp, _ = http.Get(srv.URL + "/api/notes")
	var list struct{ Notes []notes.Note }
	_ = json.NewDecoder(resp.Body).Decode(&list)
	resp.Body.Close()
	if len(list.Notes) != 1 || list.Notes[0].Text != "hello" {
		t.Fatalf("list = %+v", list)
	}

	req, _ := http.NewRequest(http.MethodDelete, srv.URL+"/api/notes/"+created.ID, nil)
	resp, _ = http.DefaultClient.Do(req)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent {
		t.Fatalf("delete status = %d", resp.StatusCode)
	}
	resp, _ = http.DefaultClient.Do(req)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("second delete status = %d, want 404", resp.StatusCode)
	}
}

func TestCreateRejectsBadInput(t *testing.T) {
	srv := newTestServer()
	defer srv.Close()
	for name, body := range map[string]string{
		"not json":   `text=hello`,
		"empty text": `{"text":"   "}`,
		"too long":   `{"text":"` + strings.Repeat("x", notes.MaxTextLength+1) + `"}`,
	} {
		t.Run(name, func(t *testing.T) {
			resp, err := http.Post(srv.URL+"/api/notes", "application/json", strings.NewReader(body))
			if err != nil {
				t.Fatal(err)
			}
			resp.Body.Close()
			if resp.StatusCode != http.StatusBadRequest {
				t.Fatalf("status = %d, want 400", resp.StatusCode)
			}
		})
	}
}

func TestHealthReadyVersion(t *testing.T) {
	srv := newTestServer()
	defer srv.Close()
	for _, path := range []string{"/healthz", "/readyz", "/version"} {
		resp, err := http.Get(srv.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("%s status = %d", path, resp.StatusCode)
		}
	}
}
