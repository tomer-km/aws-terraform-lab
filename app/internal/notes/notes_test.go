package notes

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"freelab/internal/awsapi"
)

func TestValidate(t *testing.T) {
	tests := []struct {
		name    string
		in      string
		want    string
		wantErr bool
	}{
		{"trims spaces", "  hello  ", "hello", false},
		{"rejects empty", "   ", "", true},
		{"accepts max length", strings.Repeat("a", MaxTextLength), strings.Repeat("a", MaxTextLength), false},
		{"rejects too long", strings.Repeat("a", MaxTextLength+1), "", true},
		{"counts characters, not bytes", strings.Repeat("ש", MaxTextLength), strings.Repeat("ש", MaxTextLength), false},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, err := Validate(tt.in)
			if (err != nil) != tt.wantErr {
				t.Fatalf("err = %v, wantErr %v", err, tt.wantErr)
			}
			var ve *ValidationError
			if err != nil && !errors.As(err, &ve) {
				t.Fatalf("expected a ValidationError, got %T", err)
			}
			if got != tt.want {
				t.Fatalf("got %q, want %q", got, tt.want)
			}
		})
	}
}

func TestMemoryStore(t *testing.T) {
	ctx := context.Background()
	s := NewMemoryStore()
	clock := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	s.now = func() time.Time { clock = clock.Add(time.Second); return clock }

	first, err := s.Create(ctx, "first")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := s.Create(ctx, "second"); err != nil {
		t.Fatal(err)
	}
	list, _ := s.List(ctx)
	if len(list) != 2 || list[0].Text != "second" {
		t.Fatalf("expected newest first, got %+v", list)
	}
	if err := s.Delete(ctx, first.ID); err != nil {
		t.Fatal(err)
	}
	if err := s.Delete(ctx, first.ID); !errors.Is(err, ErrNotFound) {
		t.Fatalf("second delete: got %v, want ErrNotFound", err)
	}
}

// fakeDynamo is a tiny in-memory DynamoDB that understands the four calls the
// store makes. It lets us test the real request and response shapes.
type fakeDynamo struct {
	mu    sync.Mutex
	items map[string]map[string]attr
}

func (f *fakeDynamo) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if r.Header.Get("Content-Type") != dynamoContentType || r.Header.Get("Authorization") == "" {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	body, _ := io.ReadAll(r.Body)
	var in struct {
		TableName string
		Item      map[string]attr
		Key       map[string]attr
	}
	_ = json.Unmarshal(body, &in)
	fail := func(typ string) {
		w.WriteHeader(http.StatusBadRequest)
		_, _ = io.WriteString(w, `{"__type":"com.amazonaws.dynamodb.v20120810#`+typ+`","message":"`+typ+`"}`)
	}
	switch strings.TrimPrefix(r.Header.Get("X-Amz-Target"), "DynamoDB_20120810.") {
	case "PutItem":
		if _, exists := f.items[in.Item["id"].S]; exists {
			fail("ConditionalCheckFailedException")
			return
		}
		f.items[in.Item["id"].S] = in.Item
		_, _ = io.WriteString(w, `{}`)
	case "Scan":
		items := make([]map[string]attr, 0, len(f.items))
		for _, it := range f.items {
			items = append(items, it)
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"Items": items})
	case "DeleteItem":
		if _, exists := f.items[in.Key["id"].S]; !exists {
			fail("ConditionalCheckFailedException")
			return
		}
		delete(f.items, in.Key["id"].S)
		_, _ = io.WriteString(w, `{}`)
	case "DescribeTable":
		_, _ = io.WriteString(w, `{"Table":{"TableStatus":"ACTIVE"}}`)
	default:
		fail("UnknownOperationException")
	}
}

type staticCreds struct{}

func (staticCreds) Retrieve(context.Context) (awsapi.Credentials, error) {
	return awsapi.Credentials{AccessKeyID: "a", SecretAccessKey: "b"}, nil
}

func TestDynamoStoreAgainstFake(t *testing.T) {
	srv := httptest.NewServer(&fakeDynamo{items: map[string]map[string]attr{}})
	defer srv.Close()
	store := &DynamoStore{
		Table: "freelab-notes",
		Client: &awsapi.Client{
			Region:      "eu-central-1",
			Credentials: staticCreds{},
			HTTPClient:  srv.Client(),
			Endpoint:    func(string) string { return srv.URL + "/" },
		},
	}
	ctx := context.Background()

	if err := store.Ping(ctx); err != nil {
		t.Fatalf("Ping: %v", err)
	}
	n, err := store.Create(ctx, "  stored in dynamo  ")
	if err != nil {
		t.Fatal(err)
	}
	if n.Text != "stored in dynamo" {
		t.Fatalf("text was not trimmed: %q", n.Text)
	}
	list, err := store.List(ctx)
	if err != nil || len(list) != 1 || list[0].ID != n.ID || list[0].CreatedAt.IsZero() {
		t.Fatalf("List = %+v, %v", list, err)
	}
	if err := store.Delete(ctx, n.ID); err != nil {
		t.Fatal(err)
	}
	if err := store.Delete(ctx, n.ID); !errors.Is(err, ErrNotFound) {
		t.Fatalf("got %v, want ErrNotFound", err)
	}
	if _, err := store.Create(ctx, ""); err == nil {
		t.Fatal("empty text must be rejected before calling DynamoDB")
	}
}
