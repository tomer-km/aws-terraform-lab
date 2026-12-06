// Command web runs the public web tier.
//
// Configuration (environment variables):
//
//	PORT          listen port (default 8080; 80 on EC2)
//	API_URLS      comma-separated API base URLs (default http://localhost:8081)
//	BANNER_PARAM  SSM parameter name for the home page banner (optional)
//	BANNER        fallback banner text
//	AWS_REGION    Region; on EC2 it is read from instance metadata when unset
//	LOG_LEVEL     info (default) or debug
package main

import (
	"context"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"freelab/internal/awsapi"
	"freelab/internal/httpx"
	"freelab/internal/platform"
	"freelab/internal/web"
)

func main() {
	logger := platform.NewLogger("web")
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	imds := awsapi.NewIMDS()
	instance := platform.InstanceID(ctx, imds)

	var apiURLs []string
	for _, u := range strings.Split(platform.Getenv("API_URLS", "http://localhost:8081"), ",") {
		if u = strings.TrimSpace(u); u != "" {
			apiURLs = append(apiURLs, u)
		}
	}

	banner := web.NewBanner(platform.Getenv("BANNER", "Running on the AWS free tier."))
	if param := platform.Getenv("BANNER_PARAM", ""); param != "" {
		region, err := platform.Region(ctx, imds)
		if err != nil {
			logger.Warn("cannot determine the AWS Region; the banner stays static", "error", err)
		} else {
			client := &awsapi.Client{Region: region, Credentials: awsapi.DefaultProvider(imds)}
			go banner.Watch(ctx, client, param, time.Minute, logger)
		}
	}

	srv := &web.Server{
		API:      &web.APIClient{BaseURLs: apiURLs},
		Banner:   banner,
		Logger:   logger,
		Instance: instance,
	}
	logger.Info("starting", "api_urls", apiURLs)
	addr := ":" + platform.Getenv("PORT", "8080")
	if err := httpx.Serve(ctx, addr, srv.Handler(), logger); err != nil {
		logger.Error("server stopped", "error", err)
		os.Exit(1)
	}
}
