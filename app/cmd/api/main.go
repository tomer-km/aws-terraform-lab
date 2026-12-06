// Command api runs the internal notes API.
//
// Configuration (environment variables):
//
//	PORT        listen port (default 8081)
//	TABLE_NAME  DynamoDB table; when empty, an in-memory store is used
//	AWS_REGION  Region; on EC2 it is read from instance metadata when unset
//	LOG_LEVEL   info (default) or debug
package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"freelab/internal/api"
	"freelab/internal/awsapi"
	"freelab/internal/httpx"
	"freelab/internal/notes"
	"freelab/internal/platform"
)

func main() {
	logger := platform.NewLogger("api")
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	imds := awsapi.NewIMDS()
	instance := platform.InstanceID(ctx, imds)

	var store notes.Store
	if table := platform.Getenv("TABLE_NAME", ""); table == "" {
		logger.Warn("TABLE_NAME is not set; using the in-memory store (data is lost on restart)")
		store = notes.NewMemoryStore()
	} else {
		region, err := platform.Region(ctx, imds)
		if err != nil {
			logger.Error("cannot determine the AWS Region; set AWS_REGION", "error", err)
			os.Exit(1)
		}
		store = &notes.DynamoStore{
			Table: table,
			Client: &awsapi.Client{
				Region:      region,
				Credentials: awsapi.DefaultProvider(imds),
			},
		}
		logger.Info("using DynamoDB", "table", table, "region", region)
	}

	srv := &api.Server{Store: store, Logger: logger, Instance: instance}
	addr := ":" + platform.Getenv("PORT", "8081")
	if err := httpx.Serve(ctx, addr, srv.Handler(), logger); err != nil {
		logger.Error("server stopped", "error", err)
		os.Exit(1)
	}
}
