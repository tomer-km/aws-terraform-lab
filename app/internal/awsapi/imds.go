package awsapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// DefaultIMDSEndpoint is the link-local address of the EC2 instance metadata service.
const DefaultIMDSEndpoint = "http://169.254.169.254"

// tokenTTL is how long an IMDSv2 session token lives (the maximum is 6 hours).
const tokenTTL = 6 * time.Hour

// IMDS is a minimal IMDSv2 client.
//
// Best practice: require IMDSv2 on every instance (Terraform sets
// http_tokens = "required"). IMDSv2 needs a session token obtained with a PUT
// request, which blocks the classic SSRF attack where an app was tricked into
// fetching role credentials with a plain GET.
type IMDS struct {
	Endpoint string
	Client   *http.Client

	mu      sync.Mutex
	token   string
	expires time.Time
}

// NewIMDS returns a client with a short timeout, so code running outside EC2
// (for example on a laptop) fails fast instead of hanging.
func NewIMDS() *IMDS {
	return &IMDS{Endpoint: DefaultIMDSEndpoint, Client: &http.Client{Timeout: time.Second}}
}

func (m *IMDS) sessionToken(ctx context.Context) (string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.token != "" && time.Now().Before(m.expires.Add(-time.Minute)) {
		return m.token, nil
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPut, m.Endpoint+"/latest/api/token", nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("X-aws-ec2-metadata-token-ttl-seconds", strconv.Itoa(int(tokenTTL.Seconds())))
	token, err := m.do(req)
	if err != nil {
		return "", fmt.Errorf("awsapi: get IMDSv2 token: %w", err)
	}
	m.token, m.expires = token, time.Now().Add(tokenTTL)
	return m.token, nil
}

// Get returns a metadata value, for example Get(ctx, "instance-id").
func (m *IMDS) Get(ctx context.Context, path string) (string, error) {
	token, err := m.sessionToken(ctx)
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, m.Endpoint+"/latest/meta-data/"+path, nil)
	if err != nil {
		return "", err
	}
	req.Header.Set("X-aws-ec2-metadata-token", token)
	return m.do(req)
}

// InstanceID returns the EC2 instance ID, for example i-0abc123.
func (m *IMDS) InstanceID(ctx context.Context) (string, error) {
	return m.Get(ctx, "instance-id")
}

// Region returns the Region the instance runs in, for example eu-central-1.
func (m *IMDS) Region(ctx context.Context) (string, error) {
	return m.Get(ctx, "placement/region")
}

func (m *IMDS) do(req *http.Request) (string, error) {
	resp, err := m.Client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if err != nil {
		return "", err
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("awsapi: IMDS %s %s: status %d", req.Method, req.URL.Path, resp.StatusCode)
	}
	return string(body), nil
}

// InstanceRoleProvider returns the temporary credentials of the instance
// profile role. AWS rotates them automatically, hours before they expire.
type InstanceRoleProvider struct{ IMDS *IMDS }

// Retrieve implements CredentialsProvider.
func (p *InstanceRoleProvider) Retrieve(ctx context.Context) (Credentials, error) {
	list, err := p.IMDS.Get(ctx, "iam/security-credentials/")
	if err != nil {
		return Credentials{}, fmt.Errorf("awsapi: no instance profile role: %w", err)
	}
	role := strings.TrimSpace(strings.SplitN(list, "\n", 2)[0])
	if role == "" {
		return Credentials{}, errors.New("awsapi: instance has no IAM role attached")
	}
	raw, err := p.IMDS.Get(ctx, "iam/security-credentials/"+role)
	if err != nil {
		return Credentials{}, err
	}
	var v struct {
		Code            string
		AccessKeyID     string `json:"AccessKeyId"`
		SecretAccessKey string
		Token           string
		Expiration      time.Time
	}
	if err := json.Unmarshal([]byte(raw), &v); err != nil {
		return Credentials{}, fmt.Errorf("awsapi: decode role credentials: %w", err)
	}
	if v.Code != "" && v.Code != "Success" {
		return Credentials{}, fmt.Errorf("awsapi: IMDS returned code %q", v.Code)
	}
	return Credentials{
		AccessKeyID:     v.AccessKeyID,
		SecretAccessKey: v.SecretAccessKey,
		SessionToken:    v.Token,
		Expires:         v.Expiration,
	}, nil
}
