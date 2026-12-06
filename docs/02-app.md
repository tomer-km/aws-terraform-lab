# The App

Two small Go services in one module (`app/`), built with the standard library only.

```
app/
  cmd/api/            API tier main: config from env, wiring, graceful shutdown
  cmd/web/            web tier main
  internal/api/       API HTTP handlers
  internal/web/       web handlers, HTML template, API client, banner watcher
  internal/notes/     the Note model, validation, MemoryStore and DynamoStore
  internal/awsapi/    minimal AWS client: credentials, IMDSv2, SigV4, JSON protocol
  internal/httpx/     JSON helpers, request logging, server with timeouts
  internal/platform/  env helpers, logger, instance ID and Region discovery
  internal/buildinfo/ Version, stamped in at build time
```

## Endpoints

| Service | Route | Purpose |
| --- | --- | --- |
| api | `GET /healthz` | Liveness: the process is up. |
| api | `GET /readyz` | Readiness: DynamoDB answers (`DescribeTable` says ACTIVE). |
| api | `GET /version` | `{"service","version","instance"}` |
| api | `GET /api/notes` | List notes. |
| api | `POST /api/notes` | Create a note. JSON body `{"text": "..."}`, up to 280 characters, 4 KB request limit. |
| api | `DELETE /api/notes/{id}` | Delete a note: 204, or 404 if it doesn't exist. |
| web | `GET /` | The page. |
| web | `POST /notes`, `POST /notes/{id}/delete` | Form handlers (Post/Redirect/Get). |
| web | `GET /api/notes` | Proxy to the API, with an `X-Api-Served-By` header. |
| web | `GET /healthz`, `/readyz`, `/version` | Same idea; `/version` also reports the API's version and instance. |

Every response carries `X-Served-By: <instance id>`, handy for seeing load balancing work.

## Configuration

All from environment variables (12-factor style). On EC2 they come from `/etc/freelab/<service>.env`, written by user data.

| Variable | Service | Default | Notes |
| --- | --- | --- | --- |
| `PORT` | both | 8081 api, 8080 web | 80 for web on EC2 |
| `TABLE_NAME` | api | empty | Empty means an in-memory store (local development) |
| `API_URLS` | web | `http://localhost:8081` | Comma-separated |
| `BANNER_PARAM` | web | empty | SSM parameter name, re-read every minute |
| `BANNER` | web | "Running on the AWS free tier." | Fallback text |
| `AWS_REGION` | both | from instance metadata | |
| `INSTANCE_ID` | both | from instance metadata, then hostname | Set it locally |
| `LOG_LEVEL` | both | info | `debug` also logs health checks |

## Running it locally

```bash
make run-api          # terminal 1: in-memory store on :8081
make run-web          # terminal 2: http://localhost:8080
make test             # unit tests with the race detector
```

## Notes on each part

**Health vs readiness.** `/healthz` answers "should this process be restarted?", `/readyz` answers "should it get traffic?". Mixing them up causes outages: if liveness checked the database, a database blip would make every instance restart at once. The deploy agent uses `/healthz` so an API outage never makes it roll back a good web release.

**Graceful shutdown.** `httpx.Serve` listens for SIGTERM (what `systemctl stop` sends), stops accepting connections and gives in-flight requests 10 seconds to finish. Kubernetes, ECS and systemd all stop processes this way.

**Server timeouts.** Go's `http.Server` has no timeouts by default, which lets slow clients hold connections forever (Slowloris). `ReadHeaderTimeout`, `ReadTimeout`, `WriteTimeout` and `IdleTimeout` are all set.

**Structured logs.** One JSON line per request with method, path, status, bytes and duration, via `log/slog`. CloudWatch Logs can then filter on fields: the 5xx metric filter is just `{ $.status >= 500 }`.

**Input limits.** `http.MaxBytesReader` caps request bodies at 4 KB, and notes are validated (non-empty, at most 280 characters) before they reach DynamoDB.

**Security headers.** A strict Content-Security-Policy (no scripts at all, and `frame-ancestors 'none'`, the modern replacement for `X-Frame-Options`), plus `X-Content-Type-Options` and `Referrer-Policy`. `html/template` escapes everything by default, which handles XSS in the page itself.

**The AWS client (`internal/awsapi`).** Normally you'd use the AWS SDK for Go. This project hand-writes the small part it needs, which is a good way to understand what the SDK does for you:

- **Credentials chain:** environment variables first, then the instance role through IMDSv2. Cached and refreshed 5 minutes before they expire.
- **IMDSv2:** a `PUT` to get a session token, then `GET`s with that token. A token request can't be forged by a simple SSRF, which usually only allows `GET`.
- **SigV4 signing:** canonical request, string to sign, a signing key derived from the secret through HMAC chains (date, Region, service), then the signature. The test checks it against AWS's published test vector.
- **JSON protocol:** DynamoDB and SSM take a `POST` with an `X-Amz-Target` header naming the operation. Throttling and 5xx errors are retried 3 times with backoff, which is what the SDK does too.

**DynamoDB access.** `PutItem` with `attribute_not_exists(id)` so a random ID collision can never overwrite a note, and `DeleteItem` with `attribute_exists(id)` so deleting a missing note returns 404 instead of silently succeeding. Conditional writes are a common interview topic.

**Version stamping.** `go build -ldflags "-X freelab/internal/buildinfo.Version=r42-1a2b3c4"` sets the version at link time. `/version` exposes it, and the smoke test uses it to know when a rollout is done.

**Testing approach.** Unit tests use fakes, not mocks of every call: an in-memory store, a fake DynamoDB HTTP server, a fake IMDS. The handler tests use `httptest`. No AWS account is needed to run them.

## Interview angles

- "How would you make this production-ready?" Readiness checks, graceful shutdown, timeouts, structured logs and limits are already here. Next: metrics (RED: rate, errors, duration), tracing, and replacing Scan with Query on a proper key design.
- "What's the difference between liveness and readiness probes?" See above, and note Kubernetes also has startup probes for slow starters.
- "How does the SDK get credentials on EC2?" The default credential chain ending at IMDS, as implemented here.
