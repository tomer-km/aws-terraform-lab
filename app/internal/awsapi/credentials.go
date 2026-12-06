// Package awsapi is a tiny, dependency-free AWS client: credentials from the
// environment or the EC2 instance metadata service, Signature Version 4
// signing, and the JSON protocol that DynamoDB and SSM use.
//
// NOTE: In a real service, use the AWS SDK for Go v2. It adds every credential
// source, smarter retries, and every API. This package exists so the lab
// builds with the Go standard library only, and so you can read exactly what
// happens when an AWS API call is signed and sent. That knowledge pays off in
// interviews ("how does an EC2 instance get credentials?").
package awsapi

import (
	"context"
	"errors"
	"os"
	"sync"
	"time"
)

// Credentials are AWS access keys. On EC2 they are temporary and come from the
// instance profile through the instance metadata service.
type Credentials struct {
	AccessKeyID     string
	SecretAccessKey string
	SessionToken    string
	Expires         time.Time // zero means the credentials don't expire
}

// CredentialsProvider returns credentials to sign requests with.
type CredentialsProvider interface {
	Retrieve(ctx context.Context) (Credentials, error)
}

// EnvProvider reads the standard AWS_* environment variables. It is handy for
// testing locally against real AWS with short-lived credentials, for example
// after: eval "$(aws configure export-credentials --format env)"
type EnvProvider struct{}

// Retrieve implements CredentialsProvider.
func (EnvProvider) Retrieve(context.Context) (Credentials, error) {
	id := os.Getenv("AWS_ACCESS_KEY_ID")
	secret := os.Getenv("AWS_SECRET_ACCESS_KEY")
	if id == "" || secret == "" {
		return Credentials{}, errors.New("awsapi: AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY are not set")
	}
	return Credentials{
		AccessKeyID:     id,
		SecretAccessKey: secret,
		SessionToken:    os.Getenv("AWS_SESSION_TOKEN"),
	}, nil
}

// refreshWindow is how long before expiry cached credentials are refreshed.
const refreshWindow = 5 * time.Minute

// CachingProvider caches credentials until shortly before they expire, so the
// app doesn't call the metadata service on every request.
type CachingProvider struct {
	Source CredentialsProvider
	Now    func() time.Time

	mu    sync.Mutex
	creds Credentials
	valid bool
}

// Retrieve implements CredentialsProvider.
func (p *CachingProvider) Retrieve(ctx context.Context) (Credentials, error) {
	p.mu.Lock()
	defer p.mu.Unlock()

	now := time.Now
	if p.Now != nil {
		now = p.Now
	}
	if p.valid && (p.creds.Expires.IsZero() || now().Before(p.creds.Expires.Add(-refreshWindow))) {
		return p.creds, nil
	}
	creds, err := p.Source.Retrieve(ctx)
	if err != nil {
		return Credentials{}, err
	}
	p.creds, p.valid = creds, true
	return creds, nil
}

// DefaultProvider uses environment variables when they are set, and the EC2
// instance profile otherwise. It mirrors the SDKs' default chain in miniature.
func DefaultProvider(imds *IMDS) CredentialsProvider {
	if os.Getenv("AWS_ACCESS_KEY_ID") != "" {
		return EnvProvider{}
	}
	return &CachingProvider{Source: &InstanceRoleProvider{IMDS: imds}}
}
