// Package notes is the app's domain: short text notes, stored in memory for
// local development or in DynamoDB on AWS.
package notes

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"
	"unicode/utf8"
)

// MaxTextLength is the longest note allowed, in characters.
const MaxTextLength = 280

// Note is one note.
type Note struct {
	ID        string    `json:"id"`
	Text      string    `json:"text"`
	CreatedAt time.Time `json:"created_at"`
}

// ErrNotFound means the note doesn't exist.
var ErrNotFound = errors.New("note not found")

// ValidationError explains why input was rejected. Handlers turn it into a 400.
type ValidationError struct{ Reason string }

func (e *ValidationError) Error() string { return e.Reason }

// Store persists notes. Two implementations satisfy it: MemoryStore and
// DynamoStore. Coding against an interface keeps handlers testable without AWS.
type Store interface {
	List(ctx context.Context) ([]Note, error)
	Create(ctx context.Context, text string) (Note, error)
	Delete(ctx context.Context, id string) error
	// Ping checks that the backing store is reachable (used by /readyz).
	Ping(ctx context.Context) error
}

// Validate trims text and checks its length.
func Validate(text string) (string, error) {
	t := strings.TrimSpace(text)
	if t == "" {
		return "", &ValidationError{Reason: "text must not be empty"}
	}
	if n := utf8.RuneCountInString(t); n > MaxTextLength {
		return "", &ValidationError{Reason: fmt.Sprintf("text is %d characters; the limit is %d", n, MaxTextLength)}
	}
	return t, nil
}

// NewID returns a random 24-character hex ID.
func NewID() string {
	b := make([]byte, 12)
	if _, err := rand.Read(b); err != nil {
		panic(err) // crypto/rand never fails on supported platforms
	}
	return hex.EncodeToString(b)
}

// sortNewestFirst orders notes by creation time, newest first, with a stable
// tie-break on ID.
func sortNewestFirst(list []Note) {
	sort.Slice(list, func(i, j int) bool {
		if !list[i].CreatedAt.Equal(list[j].CreatedAt) {
			return list[i].CreatedAt.After(list[j].CreatedAt)
		}
		return list[i].ID < list[j].ID
	})
}
