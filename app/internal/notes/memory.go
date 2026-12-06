package notes

import (
	"context"
	"sync"
	"time"
)

// MemoryStore keeps notes in memory. It's for local development and tests;
// everything is lost on restart.
type MemoryStore struct {
	mu    sync.Mutex
	notes map[string]Note
	now   func() time.Time
}

// NewMemoryStore returns an empty store.
func NewMemoryStore() *MemoryStore {
	return &MemoryStore{notes: map[string]Note{}, now: time.Now}
}

// List implements Store.
func (s *MemoryStore) List(context.Context) ([]Note, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]Note, 0, len(s.notes))
	for _, n := range s.notes {
		out = append(out, n)
	}
	sortNewestFirst(out)
	return out, nil
}

// Create implements Store.
func (s *MemoryStore) Create(_ context.Context, text string) (Note, error) {
	text, err := Validate(text)
	if err != nil {
		return Note{}, err
	}
	n := Note{ID: NewID(), Text: text, CreatedAt: s.now().UTC()}
	s.mu.Lock()
	s.notes[n.ID] = n
	s.mu.Unlock()
	return n, nil
}

// Delete implements Store.
func (s *MemoryStore) Delete(_ context.Context, id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, ok := s.notes[id]; !ok {
		return ErrNotFound
	}
	delete(s.notes, id)
	return nil
}

// Ping implements Store.
func (s *MemoryStore) Ping(context.Context) error { return nil }
