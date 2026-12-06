// Package web is the public web tier. It renders the notes page and calls the
// private API over the VPC network; it never talks to DynamoDB itself.
package web

import (
	"context"
	"embed"
	"errors"
	"html/template"
	"log/slog"
	"net/http"
	"net/url"
	"time"

	"freelab/internal/buildinfo"
	"freelab/internal/httpx"
	"freelab/internal/notes"
)

//go:embed templates/page.html
var templateFS embed.FS

var pageTemplate = template.Must(template.New("page.html").Funcs(template.FuncMap{
	"since": func(t time.Time) string { return time.Since(t).Round(time.Second).String() },
}).ParseFS(templateFS, "templates/page.html"))

// Server holds the web tier's dependencies.
type Server struct {
	API      *APIClient
	Banner   *Banner
	Logger   *slog.Logger
	Instance string
}

// Handler returns the web tier's routes.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", s.home)
	mux.HandleFunc("POST /notes", s.createNote)
	mux.HandleFunc("POST /notes/{id}/delete", s.deleteNote)
	mux.HandleFunc("GET /api/notes", s.proxyNotes)
	mux.HandleFunc("GET /healthz", s.healthz)
	mux.HandleFunc("GET /readyz", s.readyz)
	mux.HandleFunc("GET /version", s.version)
	return httpx.ServedBy(s.Instance, httpx.Logging(s.Logger, securityHeaders(mux)))
}

// securityHeaders sets a baseline of browser security headers.
// Best practice: a strict Content-Security-Policy stops injected scripts from
// running even if an XSS bug slips through.
func securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h := w.Header()
		h.Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'")
		h.Set("X-Content-Type-Options", "nosniff")
		h.Set("Referrer-Policy", "no-referrer")
		next.ServeHTTP(w, r)
	})
}

type pageData struct {
	Banner      string
	Notes       []notes.Note
	Error       string
	MaxLen      int
	WebVersion  string
	WebInstance string
	APIInstance string
}

func (s *Server) home(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()

	data := pageData{
		Banner:      s.Banner.Get(),
		MaxLen:      notes.MaxTextLength,
		WebVersion:  buildinfo.Version,
		WebInstance: s.Instance,
		Error:       r.URL.Query().Get("error"),
	}
	list, servedBy, err := s.API.ListNotes(ctx)
	if err != nil {
		s.Logger.Error("list notes", "error", err)
		data.Error = "The API is unavailable right now, so notes can't be shown. Check the api instance."
	}
	data.Notes, data.APIInstance = list, servedBy

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	if err := pageTemplate.Execute(w, data); err != nil {
		s.Logger.Error("render page", "error", err)
	}
}

func (s *Server) createNote(w http.ResponseWriter, r *http.Request) {
	r.Body = http.MaxBytesReader(w, r.Body, 4<<10)
	if err := r.ParseForm(); err != nil {
		redirectWithError(w, r, "The form could not be read.")
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()

	err := s.API.CreateNote(ctx, r.PostFormValue("text"))
	var statusErr *APIStatusError
	switch {
	case errors.As(err, &statusErr) && statusErr.StatusCode == http.StatusBadRequest:
		redirectWithError(w, r, statusErr.Message)
	case err != nil:
		s.Logger.Error("create note", "error", err)
		redirectWithError(w, r, "Could not save the note. Is the API up?")
	default:
		// Post/Redirect/Get: a browser refresh won't submit the form twice.
		http.Redirect(w, r, "/", http.StatusSeeOther)
	}
}

func (s *Server) deleteNote(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	if err := s.API.DeleteNote(ctx, r.PathValue("id")); err != nil {
		s.Logger.Error("delete note", "error", err)
		redirectWithError(w, r, "Could not delete the note.")
		return
	}
	http.Redirect(w, r, "/", http.StatusSeeOther)
}

func redirectWithError(w http.ResponseWriter, r *http.Request, msg string) {
	http.Redirect(w, r, "/?error="+url.QueryEscape(msg), http.StatusSeeOther)
}

func (s *Server) proxyNotes(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 3*time.Second)
	defer cancel()
	list, servedBy, err := s.API.ListNotes(ctx)
	if err != nil {
		s.Logger.Error("list notes", "error", err)
		httpx.WriteError(w, http.StatusBadGateway, "api unavailable")
		return
	}
	w.Header().Set("X-Api-Served-By", servedBy)
	httpx.WriteJSON(w, http.StatusOK, map[string]any{"notes": list})
}

// healthz is liveness only: it doesn't call the API, so an API outage never
// makes the deploy agent roll back a healthy web binary.
func (s *Server) healthz(w http.ResponseWriter, _ *http.Request) {
	httpx.WriteJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

// readyz also checks that at least one API instance answers.
func (s *Server) readyz(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if _, err := s.API.Version(ctx); err != nil {
		httpx.WriteError(w, http.StatusServiceUnavailable, "api unavailable")
		return
	}
	httpx.WriteJSON(w, http.StatusOK, map[string]string{"status": "ready"})
}

// version reports both tiers' versions. The pipeline polls it after a release
// and only goes green once web and api both run the new build.
func (s *Server) version(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	out := map[string]string{
		"service":  "web",
		"version":  buildinfo.Version,
		"instance": s.Instance,
	}
	if v, err := s.API.Version(ctx); err == nil {
		out["api_version"], out["api_instance"] = v.Version, v.Instance
	} else {
		out["api_version"] = "unavailable"
	}
	httpx.WriteJSON(w, http.StatusOK, out)
}
