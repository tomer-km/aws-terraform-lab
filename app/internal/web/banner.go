package web

import (
	"context"
	"log/slog"
	"sync/atomic"
	"time"

	"freelab/internal/awsapi"
)

// Banner is a message shown on the home page. It comes from an SSM Parameter
// Store parameter, so you can change it without a deploy:
//
//	aws ssm put-parameter --name /freelab/web/banner --type String --overwrite --value "New message"
//
// This is the "runtime configuration" pattern. Standard parameters are free.
type Banner struct {
	value atomic.Value
}

// NewBanner returns a banner with a default message.
func NewBanner(initial string) *Banner {
	b := &Banner{}
	b.value.Store(initial)
	return b
}

// Get returns the current message.
func (b *Banner) Get() string { return b.value.Load().(string) }

// Set replaces the message.
func (b *Banner) Set(s string) { b.value.Store(s) }

// Watch refreshes the banner from SSM every interval until ctx is cancelled.
// Errors are logged and the last good value is kept, so an SSM outage never
// breaks the page.
func (b *Banner) Watch(ctx context.Context, client *awsapi.Client, name string, every time.Duration, logger *slog.Logger) {
	fetch := func() {
		callCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
		defer cancel()
		var out struct {
			Parameter struct {
				Value string `json:"Value"`
			} `json:"Parameter"`
		}
		err := client.CallJSON(callCtx, "ssm", "AmazonSSM.GetParameter", "application/x-amz-json-1.1",
			map[string]any{"Name": name}, &out)
		if err != nil {
			logger.Warn("banner refresh failed; keeping the last value", "parameter", name, "error", err)
			return
		}
		if out.Parameter.Value != b.Get() {
			logger.Info("banner updated", "parameter", name)
			b.Set(out.Parameter.Value)
		}
	}

	fetch()
	ticker := time.NewTicker(every)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			fetch()
		}
	}
}
