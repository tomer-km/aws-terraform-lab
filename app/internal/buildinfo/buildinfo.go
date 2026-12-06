// Package buildinfo holds values stamped into the binary at build time.
package buildinfo

// Version is set by the build:
//
//	go build -ldflags "-X freelab/internal/buildinfo.Version=r42-abc1234" ./cmd/api
//
// Best practice: bake the version into the artifact itself, so every running
// process can tell you exactly which build it is (see the /version endpoints).
// The deploy pipeline uses that endpoint to confirm a rollout finished.
var Version = "dev"
