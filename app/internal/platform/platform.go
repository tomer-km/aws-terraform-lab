// Package platform answers "where am I running?" for both services: logger
// setup, configuration from environment variables, instance ID and Region.
package platform

import (
	"context"
	"log/slog"
	"os"
	"strings"
	"time"

	"freelab/internal/awsapi"
	"freelab/internal/buildinfo"
)

// Getenv returns the variable or a default.
//
// Best practice (twelve-factor config): configuration comes from the
// environment. On EC2, systemd loads it from /etc/freelab/<service>.env,
// which Terraform writes through user data.
func Getenv(key, def string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return def
}

// NewLogger returns a JSON logger tagged with the service name and version.
// Set LOG_LEVEL=debug to see health check requests too.
func NewLogger(service string) *slog.Logger {
	level := slog.LevelInfo
	if strings.EqualFold(os.Getenv("LOG_LEVEL"), "debug") {
		level = slog.LevelDebug
	}
	h := slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{Level: level})
	return slog.New(h).With("service", service, "version", buildinfo.Version)
}

// InstanceID returns INSTANCE_ID if set, else the EC2 instance ID, else the hostname.
func InstanceID(ctx context.Context, imds *awsapi.IMDS) string {
	if v := os.Getenv("INSTANCE_ID"); v != "" {
		return v
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	if id, err := imds.InstanceID(ctx); err == nil && id != "" {
		return id
	}
	host, _ := os.Hostname()
	return host
}

// Region returns AWS_REGION or AWS_DEFAULT_REGION, else the instance's Region.
func Region(ctx context.Context, imds *awsapi.IMDS) (string, error) {
	for _, k := range []string{"AWS_REGION", "AWS_DEFAULT_REGION"} {
		if v := os.Getenv(k); v != "" {
			return v, nil
		}
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	return imds.Region(ctx)
}
