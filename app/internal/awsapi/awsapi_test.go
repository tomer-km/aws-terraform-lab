package awsapi

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// The values below are AWS's published Signature Version 4 example
// (IAM ListUsers, 30 August 2015).
const (
	exampleAccessKey = "AKIDEXAMPLE"
	exampleSecret    = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
)

func TestSigningKeyMatchesAWSExample(t *testing.T) {
	got := hex.EncodeToString(signingKey(exampleSecret, "20150830", "us-east-1", "iam"))
	want := "c4afb1cc5771d871763a393e44b703571b55cc28424d1a5e86da6ed3c154a4b9"
	if got != want {
		t.Fatalf("signing key = %s, want %s", got, want)
	}
}

func TestSignMatchesAWSExample(t *testing.T) {
	req, err := http.NewRequest(http.MethodGet, "https://iam.amazonaws.com/?Action=ListUsers&Version=2010-05-08", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
	now := time.Date(2015, 8, 30, 12, 36, 0, 0, time.UTC)

	Sign(req, nil, Credentials{AccessKeyID: exampleAccessKey, SecretAccessKey: exampleSecret}, "us-east-1", "iam", now)

	want := "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/iam/aws4_request, " +
		"SignedHeaders=content-type;host;x-amz-date, " +
		"Signature=5d672d79c15b13162d9279b0855cfba6789a8edb4c82c400e06b5924a6f2b5d7"
	if got := req.Header.Get("Authorization"); got != want {
		t.Fatalf("Authorization =\n  %s\nwant\n  %s", got, want)
	}
	if got := req.Header.Get("X-Amz-Date"); got != "20150830T123600Z" {
		t.Fatalf("X-Amz-Date = %s", got)
	}
}

func TestSignAddsSessionToken(t *testing.T) {
	req, _ := http.NewRequest(http.MethodPost, "https://dynamodb.eu-central-1.amazonaws.com/", nil)
	Sign(req, []byte("{}"), Credentials{AccessKeyID: "a", SecretAccessKey: "b", SessionToken: "tok"}, "eu-central-1", "dynamodb", time.Now())
	if req.Header.Get("X-Amz-Security-Token") != "tok" {
		t.Fatal("session token header missing")
	}
	if !strings.Contains(req.Header.Get("Authorization"), "x-amz-security-token") {
		t.Fatal("session token must be part of the signed headers")
	}
}

func TestCanonicalQueryEncodesSpacesAsPercent20(t *testing.T) {
	req, _ := http.NewRequest(http.MethodGet, "https://example.com/?b=2&a=hello+world", nil)
	if got := canonicalQuery(req.URL); got != "a=hello%20world&b=2" {
		t.Fatalf("canonicalQuery = %q", got)
	}
}

func fakeIMDS(t *testing.T) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPut && r.URL.Path == "/latest/api/token" {
			if r.Header.Get("X-aws-ec2-metadata-token-ttl-seconds") == "" {
				http.Error(w, "missing ttl", http.StatusBadRequest)
				return
			}
			_, _ = io.WriteString(w, "session-token")
			return
		}
		if r.Header.Get("X-aws-ec2-metadata-token") != "session-token" {
			http.Error(w, "IMDSv2 token required", http.StatusUnauthorized)
			return
		}
		switch r.URL.Path {
		case "/latest/meta-data/instance-id":
			_, _ = io.WriteString(w, "i-0123456789abcdef0")
		case "/latest/meta-data/placement/region":
			_, _ = io.WriteString(w, "eu-central-1")
		case "/latest/meta-data/iam/security-credentials/":
			_, _ = io.WriteString(w, "freelab-rt-api\n")
		case "/latest/meta-data/iam/security-credentials/freelab-rt-api":
			_ = json.NewEncoder(w).Encode(map[string]string{
				"Code":            "Success",
				"AccessKeyId":     "ASIAEXAMPLE",
				"SecretAccessKey": "secret",
				"Token":           "token",
				"Expiration":      time.Now().Add(time.Hour).UTC().Format(time.RFC3339),
			})
		default:
			http.NotFound(w, r)
		}
	}))
}

func TestIMDSAndInstanceRoleProvider(t *testing.T) {
	srv := fakeIMDS(t)
	defer srv.Close()
	imds := &IMDS{Endpoint: srv.URL, Client: srv.Client()}
	ctx := context.Background()

	id, err := imds.InstanceID(ctx)
	if err != nil || id != "i-0123456789abcdef0" {
		t.Fatalf("InstanceID = %q, %v", id, err)
	}
	region, err := imds.Region(ctx)
	if err != nil || region != "eu-central-1" {
		t.Fatalf("Region = %q, %v", region, err)
	}
	creds, err := (&InstanceRoleProvider{IMDS: imds}).Retrieve(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if creds.AccessKeyID != "ASIAEXAMPLE" || creds.SessionToken != "token" || creds.Expires.IsZero() {
		t.Fatalf("unexpected credentials: %+v", creds)
	}
}

type countingProvider struct {
	calls   atomic.Int32
	expires time.Time
}

func (p *countingProvider) Retrieve(context.Context) (Credentials, error) {
	p.calls.Add(1)
	return Credentials{AccessKeyID: "a", SecretAccessKey: "b", Expires: p.expires}, nil
}

func TestCachingProviderRefreshesBeforeExpiry(t *testing.T) {
	now := time.Date(2026, 1, 1, 12, 0, 0, 0, time.UTC)
	src := &countingProvider{expires: now.Add(time.Hour)}
	p := &CachingProvider{Source: src, Now: func() time.Time { return now }}

	for i := 0; i < 3; i++ {
		if _, err := p.Retrieve(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	if src.calls.Load() != 1 {
		t.Fatalf("expected 1 call while credentials are fresh, got %d", src.calls.Load())
	}
	now = now.Add(56 * time.Minute) // inside the 5 minute refresh window
	if _, err := p.Retrieve(context.Background()); err != nil {
		t.Fatal(err)
	}
	if src.calls.Load() != 2 {
		t.Fatalf("expected a refresh near expiry, got %d calls", src.calls.Load())
	}
}

func TestCallJSONSignsAndDecodes(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Amz-Target") != "DynamoDB_20120810.DescribeTable" {
			http.Error(w, "bad target", http.StatusBadRequest)
			return
		}
		if !strings.HasPrefix(r.Header.Get("Authorization"), "AWS4-HMAC-SHA256 Credential=a/") {
			http.Error(w, "unsigned", http.StatusForbidden)
			return
		}
		_, _ = io.WriteString(w, `{"Table":{"TableStatus":"ACTIVE"}}`)
	}))
	defer srv.Close()

	c := &Client{
		Region:      "eu-central-1",
		Credentials: staticProvider{},
		HTTPClient:  srv.Client(),
		Endpoint:    func(string) string { return srv.URL + "/" },
	}
	var out struct{ Table struct{ TableStatus string } }
	err := c.CallJSON(context.Background(), "dynamodb", "DynamoDB_20120810.DescribeTable", "application/x-amz-json-1.0",
		map[string]string{"TableName": "notes"}, &out)
	if err != nil {
		t.Fatal(err)
	}
	if out.Table.TableStatus != "ACTIVE" {
		t.Fatalf("TableStatus = %q", out.Table.TableStatus)
	}
}

func TestCallJSONRetriesServerErrorsButNotClientErrors(t *testing.T) {
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		n := calls.Add(1)
		switch r.Header.Get("X-Amz-Target") {
		case "Test.Flaky":
			if n == 1 {
				w.WriteHeader(http.StatusInternalServerError)
				_, _ = io.WriteString(w, `{"__type":"InternalServerError","message":"try again"}`)
				return
			}
			_, _ = io.WriteString(w, `{}`)
		default:
			w.WriteHeader(http.StatusBadRequest)
			_, _ = io.WriteString(w, `{"__type":"com.amazonaws.dynamodb.v20120810#ResourceNotFoundException","message":"no table"}`)
		}
	}))
	defer srv.Close()
	c := &Client{Region: "eu-central-1", Credentials: staticProvider{}, HTTPClient: srv.Client(),
		Endpoint: func(string) string { return srv.URL + "/" }}
	ctx := context.Background()

	if err := c.CallJSON(ctx, "dynamodb", "Test.Flaky", "application/x-amz-json-1.0", struct{}{}, nil); err != nil {
		t.Fatalf("flaky call should succeed after a retry: %v", err)
	}
	if calls.Load() != 2 {
		t.Fatalf("expected 2 calls, got %d", calls.Load())
	}

	calls.Store(0)
	err := c.CallJSON(ctx, "dynamodb", "Test.Missing", "application/x-amz-json-1.0", struct{}{}, nil)
	var apiErr *APIError
	if !errors.As(err, &apiErr) || apiErr.Type != "ResourceNotFoundException" {
		t.Fatalf("expected ResourceNotFoundException, got %v", err)
	}
	if calls.Load() != 1 {
		t.Fatalf("client errors must not be retried, got %d calls", calls.Load())
	}
}

type staticProvider struct{}

func (staticProvider) Retrieve(context.Context) (Credentials, error) {
	return Credentials{AccessKeyID: "a", SecretAccessKey: "b"}, nil
}
