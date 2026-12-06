# Architecture & Design Decisions

## The pieces

```
GitHub ── push ──▶ Actions ── OIDC ──▶ AWS (short-lived role credentials)
                     │
                     ├─ app.yml:       test ▶ build ▶ upload to S3 ▶ move releases/current.json
                     └─ terraform.yml: lint ▶ plan ▶ apply infra/lab

S3 artifact bucket
  releases/r42-1a2b3c4/web-linux-amd64 (+ .sha256), web-linux-arm64, api-linux-amd64, api-linux-arm64
  releases/current.json  {"version":"r42-1a2b3c4", ...}
        ▲
        │ every 5 minutes (systemd timer)
        │
EC2 web (public subnet) ──▶ EC2 api (private subnet) ──▶ DynamoDB
        │                          │
        └─ SSM, CloudWatch Logs    └─ only S3 and DynamoDB, through gateway endpoints
```

A browser request goes to the web instance's public IP on port 80. The web tier renders the page and calls the API tier on its private IP, port 8081. The API reads and writes the `freelab-notes` DynamoDB table through the DynamoDB gateway endpoint. The private subnet has no route to the internet at all.

## Request flow

1. `GET /` hits the web tier. It asks an API instance for the notes (round robin over `API_URLS`, failing over to the next one on errors).
2. The API runs a DynamoDB `Scan` (fine for a tiny table; see "What production would change" below) and returns JSON.
3. The web tier renders HTML with the notes, the banner from Parameter Store and a footer showing which instances answered.
4. `POST /notes` uses Post/Redirect/Get: the browser posts the form, the web tier creates the note through the API and redirects back to `/`, so a refresh never submits twice.

If the API is down, the page still renders with an error message. That's graceful degradation, and it's also why the web tier's `/healthz` doesn't depend on the API (see the deploy flow below).

## Deploy flow

1. CI uploads four binaries plus checksums to `releases/<version>/`, then writes `releases/current.json`. The pointer is written last, so an instance never sees a half-uploaded release.
2. On each instance, `freelab-agent.timer` runs the agent every `deploy_poll_seconds` (default 300).
3. The agent reads the pointer. If the version differs from what's running, it downloads the binary for its CPU architecture, verifies the SHA-256, installs it under `/opt/freelab/<service>/releases/<version>/` and switches the `current` symlink atomically (`ln -sfn` to a temporary name, then `mv -T`, which is a single `rename` system call).
4. It restarts the service and polls `/healthz` for 30 seconds. On failure it switches the symlink back, restarts the old version and records the bad version in `failed_version` so it doesn't retry it every 5 minutes.

This is the GitOps pull model (Argo CD and Flux work this way) on plain EC2. CI needs no network path to the instances, no SSH keys and no inventory.

## Design decisions & trade-offs

| Decision | Why | What you give up |
| --- | --- | --- |
| No NAT gateway | It bills hourly plus per GB, roughly $30+ a month. Gateway endpoints for S3 and DynamoDB are free and cover everything the API needs. | The private instances can't reach anything else: no SSM, no CloudWatch agent, no external APIs. |
| No load balancer | An ALB bills hourly too. The web tier balances across API instances itself. | No TLS termination, no health-based routing at the edge, a single public entry point. |
| Fixed private IPs for the API | `API_URLS` is known at plan time, so replacing an API instance doesn't force a new web instance. | Manual IP management. Production would use an internal ALB, Cloud Map or ECS Service Connect. |
| Pull-based deploys | No inbound access needed, natural rollback, works for a private subnet with no NAT. | Up to one poll interval of delay, and each instance deploys on its own (no coordinated rolling update). |
| Binaries in S3, not baked into AMIs | Fast releases, no Packer pipeline, free. | Instances depend on S3 at boot. Baked AMIs (immutable images) boot faster and are more reproducible. |
| Two Terraform stacks | CI needs a state bucket and roles before it can run. Splitting also limits blast radius: CI can never delete its own roles. | Bootstrap is applied by hand, once. |
| Standard library Go | No dependencies to download or patch, tiny attack surface, fast builds. | Hand-written AWS request signing instead of the AWS SDK. Fine for learning; use the SDK in real projects. |

## Security model

- **No long-lived credentials anywhere.** GitHub gets temporary credentials through OIDC; instances get them from their instance profile through IMDSv2.
- **Least privilege per job and per service.** Four CI roles (plan, apply, publisher, operator) and three runtime roles (web, api, scheduler), each with only what it calls.
- **Permission boundary.** The apply role can create IAM roles only if they carry the `freelab-rt-boundary` boundary, which forbids all IAM actions. That blocks the classic escalation: "CI creates an admin role and assumes it".
- **Network segmentation.** Security groups reference each other (`api` accepts 8081 only from `web`). The API tier's egress is limited to the S3 and DynamoDB prefix lists. The default security group is emptied.
- **Endpoint policies.** Even with valid credentials, traffic through the S3 endpoint can only read the release bucket and the Amazon Linux repositories.
- **No SSH keys.** Session Manager for the web instance, EC2 Instance Connect Endpoint (one-time keys) for the API instances.
- **IMDSv2 only, hop limit 1.** Blocks the SSRF-to-credentials attack that hit Capital One in 2019.
- **systemd sandboxing.** The services run as an unprivileged user with a read-only filesystem, no new privileges and only `CAP_NET_BIND_SERVICE` for port 80.
- **Encryption at rest everywhere it's free:** EBS (aws/ebs key), S3 (SSE-S3), DynamoDB (AWS owned key), CloudWatch Logs (default).

## What production would change

Interviewers like asking "what would you do differently with a real budget?" A good answer, in order of impact:

1. **ALB + Auto Scaling group** across at least two AZs, with a launch template. Health checks replace instances, and deploys become instance refreshes or blue/green.
2. **HTTPS** with an ACM certificate on the ALB (certificates are free; the ALB isn't), plus a WAF.
3. **Containers:** ECS on Fargate or EKS, images in ECR with scanning, and deploys through the orchestrator instead of a custom agent.
4. **NAT gateway or interface endpoints** so private workloads can reach SSM, CloudWatch and STS. With many VPCs, a central egress VPC behind a Transit Gateway.
5. **Data:** Query by key instead of Scan, point-in-time recovery and deletion protection on, on-demand or autoscaled capacity, maybe a global table.
6. **Multi-account:** separate dev, staging and prod accounts in AWS Organizations, SCPs as guardrails, IAM Identity Center for people.
7. **Observability:** metrics and traces (OpenTelemetry to CloudWatch or Prometheus and Grafana), SLOs with error-budget alerts instead of raw thresholds.
8. **Supply chain:** actions pinned to commit SHAs, signed artifacts (cosign or AWS Signer), SBOMs, provenance attestations.
