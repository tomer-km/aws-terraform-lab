// Package api is the internal notes API. It runs on the private EC2 instance,
// is reachable only from the web tier's security group, and stores notes in
// DynamoDB.
package api

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"time"

	"freelab/internal/buildinfo"
	"freelab/internal/httpx"
	"freelab/internal/notes"
)

// Server holds the API's dependencies.
type Server struct {
	Store    notes.Store
	Logger   *slog.Logger
	Instance string
}

// Handler returns the API's routes.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.healthz)
	mux.HandleFunc("GET /readyz", s.readyz)
	mux.HandleFunc("GET /version", s.version)
	mux.HandleFunc("GET /api/notes", s.listNotes)
	mux.HandleFunc("POST /api/notes", s.createNote)
	mux.HandleFunc("DELETE /api/notes/{id}", s.deleteNote)
	return httpx.ServedBy(s.Instance, httpx.Logging(s.Logger, mux))
}

// healthz is the liveness check: "is the process up?". It never checks
// dependencies, so a DynamoDB hiccup doesn't make the deploy agent roll back a
// healthy binary.
func (s *Server) healthz(w http.ResponseWriter, _ *http.Request) {
	httpx.WriteJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

// readyz is the readiness check: "can I serve traffic?". It checks DynamoDB.
// Best practice: keep liveness and readiness separate, exactly like Kubernetes
// liveness and readiness probes.
func (s *Server) readyz(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	if err := s.Store.Ping(ctx); err != nil {
		s.Logger.Warn("not ready", "error", err)
		httpx.WriteError(w, http.StatusServiceUnavailable, "store unavailable")
		return
	}
	httpx.WriteJSON(w, http.StatusOK, map[string]string{"status": "ready"})
}

func (s *Server) version(w http.ResponseWriter, _ *http.Request) {
	httpx.WriteJSON(w, http.StatusOK, map[string]string{
		"service":  "api",
		"version":  buildinfo.Version,
		"instance": s.Instance,
	})
}

func (s *Server) listNotes(w http.ResponseWriter, r *http.Request) {
	list, err := s.Store.List(r.Context())
	if err != nil {
		s.Logger.Error("list notes", "error", err)
		httpx.WriteError(w, http.StatusInternalServerError, "could not list notes")
		return
	}
	httpx.WriteJSON(w, http.StatusOK, map[string]any{"notes": list})
}

func (s *Server) createNote(w http.ResponseWriter, r *http.Request) {
	// Best practice: cap request bodies so one client can't exhaust memory.
	r.Body = http.MaxBytesReader(w, r.Body, 4<<10)
	var in struct {
		Text string `json:"text"`
	}
	if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
		httpx.WriteError(w, http.StatusBadRequest, "body must be JSON like {\"text\": \"...\"}")
		return
	}
	n, err := s.Store.Create(r.Context(), in.Text)
	var ve *notes.ValidationError
	switch {
	case errors.As(err, &ve):
		httpx.WriteError(w, http.StatusBadRequest, ve.Reason)
	case err != nil:
		s.Logger.Error("create note", "error", err)
		httpx.WriteError(w, http.StatusInternalServerError, "could not save the note")
	default:
		httpx.WriteJSON(w, http.StatusCreated, n)
	}
}

func (s *Server) deleteNote(w http.ResponseWriter, r *http.Request) {
	err := s.Store.Delete(r.Context(), r.PathValue("id"))
	switch {
	case errors.Is(err, notes.ErrNotFound):
		httpx.WriteError(w, http.StatusNotFound, "note not found")
	case err != nil:
		s.Logger.Error("delete note", "error", err)
		httpx.WriteError(w, http.StatusInternalServerError, "could not delete the note")
	default:
		w.WriteHeader(http.StatusNoContent)
	}
}
