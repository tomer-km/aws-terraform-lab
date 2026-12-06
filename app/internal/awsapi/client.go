package awsapi

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

// APIError is an error answer from an AWS API.
type APIError struct {
	StatusCode int
	Type       string // for example ResourceNotFoundException
	Message    string
}

func (e *APIError) Error() string {
	return fmt.Sprintf("aws api error: %s (status %d): %s", e.Type, e.StatusCode, e.Message)
}

// Client calls AWS JSON-protocol APIs such as DynamoDB and SSM.
type Client struct {
	Region      string
	Credentials CredentialsProvider
	HTTPClient  *http.Client

	// Endpoint overrides the service URL; tests point it at a fake server.
	Endpoint func(service string) string
	// Now overrides the clock used for signing.
	Now func() time.Time
	// MaxAttempts is the number of tries for retryable errors (default 3).
	MaxAttempts int
}

// CallJSON sends one API call. target is the X-Amz-Target header, for example
// "DynamoDB_20120810.PutItem"; contentType is application/x-amz-json-1.0 for
// DynamoDB and application/x-amz-json-1.1 for SSM.
//
// Best practice shown here: retry throttling and 5xx errors with exponential
// backoff, and never retry client errors such as validation failures.
func (c *Client) CallJSON(ctx context.Context, service, target, contentType string, in, out any) error {
	body, err := json.Marshal(in)
	if err != nil {
		return fmt.Errorf("awsapi: encode request: %w", err)
	}

	attempts := c.MaxAttempts
	if attempts <= 0 {
		attempts = 3
	}
	var lastErr error
	for attempt := 1; attempt <= attempts; attempt++ {
		respBody, err := c.send(ctx, service, target, contentType, body)
		if err == nil {
			if out == nil || len(respBody) == 0 {
				return nil
			}
			if err := json.Unmarshal(respBody, out); err != nil {
				return fmt.Errorf("awsapi: decode response: %w", err)
			}
			return nil
		}
		lastErr = err
		if !retryable(err) || attempt == attempts {
			break
		}
		backoff := time.Duration(100<<(attempt-1)) * time.Millisecond
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(backoff):
		}
	}
	return lastErr
}

func (c *Client) send(ctx context.Context, service, target, contentType string, body []byte) ([]byte, error) {
	endpoint := "https://" + service + "." + c.Region + ".amazonaws.com/"
	if c.Endpoint != nil {
		endpoint = c.Endpoint(service)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", contentType)
	req.Header.Set("X-Amz-Target", target)

	creds, err := c.Credentials.Retrieve(ctx)
	if err != nil {
		return nil, err
	}
	now := time.Now
	if c.Now != nil {
		now = c.Now
	}
	Sign(req, body, creds, c.Region, service, now())

	httpClient := c.HTTPClient
	if httpClient == nil {
		httpClient = &http.Client{Timeout: 5 * time.Second}
	}
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	respBody, err := io.ReadAll(io.LimitReader(resp.Body, 10<<20))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode == http.StatusOK {
		return respBody, nil
	}

	var e struct {
		Type     string `json:"__type"`
		Message  string `json:"message"`
		Message2 string `json:"Message"`
	}
	_ = json.Unmarshal(respBody, &e)
	apiErr := &APIError{StatusCode: resp.StatusCode, Type: e.Type, Message: e.Message}
	if apiErr.Message == "" {
		apiErr.Message = e.Message2
	}
	// Types look like "com.amazonaws.dynamodb.v20120810#ResourceNotFoundException".
	if i := strings.LastIndex(apiErr.Type, "#"); i >= 0 {
		apiErr.Type = apiErr.Type[i+1:]
	}
	return nil, apiErr
}

func retryable(err error) bool {
	var apiErr *APIError
	if !errors.As(err, &apiErr) {
		return true // network errors are worth another try
	}
	if apiErr.StatusCode >= 500 {
		return true
	}
	switch apiErr.Type {
	case "ThrottlingException", "ProvisionedThroughputExceededException", "RequestLimitExceeded":
		return true
	}
	return false
}
