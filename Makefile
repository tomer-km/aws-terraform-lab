# Local shortcuts. CI runs the same commands, so "make check" before you push
# predicts what the pipeline will say.

VERSION ?= dev-$(shell git rev-parse --short HEAD 2>/dev/null || echo local)
GOFLAGS_BUILD = -trimpath -ldflags "-s -w -X freelab/internal/buildinfo.Version=$(VERSION)"

.PHONY: help check test vet fmt agent-test build run-api run-web tf-fmt tf-validate

help: ## Show this help
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'

check: fmt vet test agent-test tf-fmt ## Everything CI checks that runs offline

test: ## Go unit tests with the race detector
	cd app && go test -race -count=1 ./...

vet: ## go vet
	cd app && go vet ./...

fmt: ## Fail if any Go file needs gofmt
	@out="$$(cd app && gofmt -l .)"; if [ -n "$$out" ]; then echo "gofmt needed: $$out"; exit 1; fi

agent-test: ## Deploy agent scenarios with fake aws and systemctl
	bash deploy/agent_test.sh

build: ## Build all four release binaries into dist/
	@mkdir -p dist
	@for svc in web api; do for arch in amd64 arm64; do \
		echo "building $$svc linux/$$arch"; \
		(cd app && CGO_ENABLED=0 GOOS=linux GOARCH=$$arch go build $(GOFLAGS_BUILD) -o ../dist/$$svc-linux-$$arch ./cmd/$$svc) || exit 1; \
	done; done

run-api: ## Run the API locally with an in-memory store on :8081
	cd app && INSTANCE_ID=local go run ./cmd/api

run-web: ## Run the web tier locally on :8080 (start run-api first)
	cd app && INSTANCE_ID=local go run ./cmd/web

tf-fmt: ## Fail if any Terraform file needs terraform fmt
	@if command -v terraform >/dev/null; then terraform fmt -check -recursive infra; else echo "terraform not installed; skipping"; fi

tf-validate: ## terraform validate both stacks (downloads providers)
	@for stack in infra/bootstrap infra/lab; do \
		terraform -chdir=$$stack init -backend=false -input=false >/dev/null && terraform -chdir=$$stack validate || exit 1; \
	done
