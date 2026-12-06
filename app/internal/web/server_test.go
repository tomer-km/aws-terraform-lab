package web

import (
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"

	"freelab/internal/api"
	"freelab/internal/notes"
)

var quiet = slog.New(slog.NewTextHandler(io.Discard, nil))

func newAPI(instance string) *httptest.Server {
	s := &api.Server{Store: notes.NewMemoryStore(), Logger: quiet, Instance: instance}
	return httptest.NewServer(s.Handler())
}

func newWeb(apiURLs ...string) *httptest.Server {
	s := &Server{
		API:      &APIClient{BaseURLs: apiURLs},
		Banner:   NewBanner("hello from the test"),
		Logger:   quiet,
		Instance: "i-web",
	}
	return httptest.NewServer(s.Handler())
}

// noRedirect lets tests inspect redirect responses.
var noRedirect = &http.Client{CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}

func TestHomeRendersNotesAndBanner(t *testing.T) {
	apiSrv := newAPI("i-api-1")
	defer apiSrv.Close()
	web := newWeb(apiSrv.URL)
	defer web.Close()

	resp, err := noRedirect.PostForm(web.URL+"/notes", url.Values{"text": {"<script>x</script>"}})
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusSeeOther {
		t.Fatalf("create status = %d, want 303", resp.StatusCode)
	}

	resp, err = http.Get(web.URL + "/")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	page := string(body)
	for _, want := range []string{"hello from the test", "&lt;script&gt;x&lt;/script&gt;", "i-api-1"} {
		if !strings.Contains(page, want) {
			t.Errorf("page is missing %q", want)
		}
	}
	if strings.Contains(page, "<script>x</script>") {
		t.Error("note text must be HTML-escaped")
	}
	if resp.Header.Get("Content-Security-Policy") == "" {
		t.Error("missing Content-Security-Policy header")
	}
}

func TestValidationErrorIsShownToTheUser(t *testing.T) {
	apiSrv := newAPI("i-api-1")
	defer apiSrv.Close()
	web := newWeb(apiSrv.URL)
	defer web.Close()

	resp, err := noRedirect.PostForm(web.URL+"/notes", url.Values{"text": {"   "}})
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if loc := resp.Header.Get("Location"); !strings.Contains(loc, "error=") {
		t.Fatalf("expected a redirect with an error message, got %q", loc)
	}
}

func TestFailsOverToHealthyAPIInstance(t *testing.T) {
	healthy := newAPI("i-api-healthy")
	defer healthy.Close()
	broken := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer broken.Close()

	web := newWeb(broken.URL, healthy.URL)
	defer web.Close()

	for i := 0; i < 4; i++ {
		resp, err := http.Get(web.URL + "/api/notes")
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("request %d: status %d, want 200 thanks to failover", i, resp.StatusCode)
		}
		if got := resp.Header.Get("X-Api-Served-By"); got != "i-api-healthy" {
			t.Fatalf("request %d served by %q", i, got)
		}
	}
}

func TestVersionReportsBothTiers(t *testing.T) {
	apiSrv := newAPI("i-api-1")
	defer apiSrv.Close()
	web := newWeb(apiSrv.URL)
	defer web.Close()

	resp, err := http.Get(web.URL + "/version")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var v map[string]string
	if err := json.NewDecoder(resp.Body).Decode(&v); err != nil {
		t.Fatal(err)
	}
	if v["service"] != "web" || v["api_instance"] != "i-api-1" || v["api_version"] == "" {
		t.Fatalf("unexpected /version: %v", v)
	}
}

func TestHomeStillRendersWhenAPIIsDown(t *testing.T) {
	web := newWeb("http://127.0.0.1:1") // nothing listens there
	defer web.Close()
	resp, err := http.Get(web.URL + "/")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !strings.Contains(string(body), "API is unavailable") {
		t.Fatalf("expected a friendly error page, got %d", resp.StatusCode)
	}
}
