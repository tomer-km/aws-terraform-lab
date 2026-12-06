# freelab: Go, Terraform, GitHub Actions & AWS on the Free Tier

A small but complete platform project to learn from and talk about in interviews. Two Go services run on EC2, store data in DynamoDB and ship through GitHub Actions. Terraform builds everything, and every design choice is made to stay inside the AWS free tier.

Every commit to `main` is tested, built for two CPU architectures, published to S3 and rolled out to the instances automatically, with health checks and automatic rollback.

## What you get

```mermaid
flowchart LR
  user([Browser]) -->|HTTP :80| web

  subgraph vpc[VPC 10.42.0.0/16]
    subgraph pub[Public subnet]
      web[EC2 web<br/>Go, port 80]
    end
    subgraph priv[Private subnet, no internet route]
      api[EC2 api<br/>Go, port 8081]
      eice[EC2 Instance<br/>Connect Endpoint]
    end
    s3gw[S3 gateway endpoint]
    ddbgw[DynamoDB gateway endpoint]
  end

  web -->|:8081| api
  api --> ddbgw --> ddb[(DynamoDB<br/>notes table)]
  api --> s3gw --> s3[(S3<br/>releases)]
  web -->|via internet gateway| s3
  web --> ssm[SSM Parameter Store<br/>banner]
  web --> cw[CloudWatch Logs<br/>metric filter, alarms]
  cw --> sns[SNS email]
  sched[EventBridge Scheduler<br/>nightly stop] -.-> web & api
  eice -.->|SSH| api
```

| Area | What's in it |
| --- | --- |
| App | Go standard library only: a web tier (HTML page, JSON proxy) and an API tier (notes in DynamoDB). Health, readiness and version endpoints, JSON logs, graceful shutdown, hand-written SigV4 signing, unit tests with fakes. |
| Deploy | A pull-based agent on each instance (systemd timer, S3 release pointer, SHA-256 verification, atomic symlink switch, health check, automatic rollback). Tested in CI with fake `aws` and `systemctl`. |
| Terraform | Two stacks: `bootstrap` (state bucket, artifact bucket, GitHub OIDC roles, permission boundary, budget) and `lab` (VPC, subnets, gateway endpoints, security groups, IAM, EC2, DynamoDB, SSM, CloudWatch, SNS, Scheduler). S3 native state locking, validation, preconditions, check blocks, free-tier-aware instance selection. |
| CI/CD | GitHub Actions with OIDC (no AWS keys anywhere): Go tests, shellcheck, cross-compiled builds, publish and smoke test; Terraform fmt, validate, tflint, checkov, PR plan comments, gated apply; weekly drift detection; start/stop, rollback and destroy workflows; Dependabot. |

## Repository layout

```
app/                    Go module: cmd/web, cmd/api, internal/...
deploy/                 freelab-agent.sh (runs on the instances) and its test
infra/bootstrap/        one-time stack, applied from your laptop
infra/lab/              everything else, applied by CI
infra/.tflint.hcl       lint rules for both stacks
.github/workflows/      app, terraform, drift, lab-power, release-rollback, lab-destroy
docs/                   notes on every part (start with 01-architecture.md)
Makefile                make help
```

## Quick start

Plan on about 30 minutes the first time.

### 0. Prerequisites

- An AWS account. Use an admin user from IAM Identity Center or an IAM user for your laptop, not the root user.
- AWS CLI v2, signed in (`aws sts get-caller-identity` works).
- Terraform 1.10 or newer (S3 native state locking needs it).
- A GitHub account and the `gh` CLI (optional, but it makes step 3 one command per variable).
- Go 1.24+ only if you want to run the app locally.

### 1. Create your GitHub repository

Create an empty repository (public or private) and push this code to its `main` branch. Note its `owner/name`; the AWS roles will trust only that repository.

Pushing triggers both workflows. They'll fail at the AWS steps until steps 2 and 3 are done. That's expected; you'll re-run them in step 5.

### 2. Apply the bootstrap stack from your laptop

```bash
cd infra/bootstrap
cp terraform.tfvars.example terraform.tfvars   # set github_repository, alert_email, region
terraform init
terraform apply
```

This creates what CI needs before CI can run: the state and artifact buckets, the GitHub OIDC provider, four CI roles, the permission boundary and a monthly budget alert. It keeps its own state locally; [docs/03-terraform.md](docs/03-terraform.md) shows how to move it into S3 afterwards.

If the account already has GitHub's OIDC provider (from another project), set `create_github_oidc_provider = false`.

### 3. Set the repository variables

```bash
terraform output github_repository_variables
gh variable set AWS_ACCOUNT_ID --body "<account id>"
gh variable set AWS_REGION     --body "<region>"
gh variable set ALERT_EMAIL    --body "<email>"
```

These are variables, not secrets: nothing in this project needs a secret. Optional variables:

| Variable | Default | Purpose |
| --- | --- | --- |
| `ALLOWED_HTTP_CIDRS` | `["0.0.0.0/0"]` | Who can open the site, for example `["203.0.113.7/32"]` |
| `SMOKE_TEST` | on | Set to `false` if you restricted `ALLOWED_HTTP_CIDRS` (GitHub's runners can't reach the site then) |
| `SCHEDULE_TIMEZONE` | `UTC` | Time zone for the nightly stop, for example `Asia/Jerusalem` |
| `API_INSTANCE_COUNT` | `1` | 1 to 3 API instances |

### 4. Protect the GitHub environments

The workflows create two environments, `infra` and `app`, the first time they run. The AWS roles trust jobs by environment name, so lock them down in **Settings > Environments**:

- For both: **Deployment branches and tags > Selected branches**, add `main`. Without this, a workflow on any branch could use the `infra` environment and reach the apply role.
- Optionally, add yourself as a **required reviewer** on `infra`. Every apply then waits for your click.

### 5. Deploy

Re-run the failed workflows from step 1 (Actions tab > the run > **Re-run all jobs**), or push any change. Then:

1. **terraform** applies the lab (about 3 to 5 minutes). The job summary shows the URL.
2. **app** publishes release `r<run>-<sha>`. The instances pull it within about 5 minutes. If the lab isn't up yet, the smoke test is skipped and the instances deploy the release as soon as they boot.
3. Confirm the SNS subscription email from AWS, or alarms won't reach you.

Open the URL, add a note, and look at the footer: it shows the web version and which web and API instances answered. `/version` returns both tiers' versions as JSON.

### 6. Make a change

Edit something in `app/` (the page template is `app/internal/web/templates/page.html`), commit and push. Watch the app workflow test, build, publish and wait for the instances to report the new version.

Open a pull request that changes `infra/lab` and the terraform workflow comments the plan on it.

## Daily use

| I want to | Do this |
| --- | --- |
| Stop or start the lab | Actions > **lab-power** > Run workflow (or let the nightly stop do it) |
| Roll back the app | Actions > **release-rollback**, run with no version to list releases, then with one |
| Change the banner live | `aws ssm put-parameter --name /freelab/web/banner --overwrite --value "hi"` |
| See logs | `aws logs tail /freelab/web --follow` |
| Shell on the web instance | `terraform output web_shell_command` (Session Manager) |
| SSH to an API instance | `terraform output api_ssh_commands` (EC2 Instance Connect Endpoint) |
| Destroy the lab | Actions > **lab-destroy**, type `destroy freelab` |

More in [docs/07-runbook.md](docs/07-runbook.md).

## Costs, in short

Built to cost nothing on the legacy 12-month free tier and very little on the newer credit-based free plan:

- No NAT gateway, no load balancer, no interface endpoints, no customer managed KMS keys: the usual surprise bills.
- Instance type picked from the types EC2 reports as free tier eligible for your account, and plan fails if you choose one that isn't.
- CPU credits in standard mode (never bills for bursts), one public IPv4 address, 8 GB gp3 volumes, provisioned DynamoDB inside the always-free 25 units.
- A nightly stop schedule and a $5 monthly budget alert.

Details and the exact free tier rules in [docs/06-free-tier-and-costs.md](docs/06-free-tier-and-costs.md). Prices and free tier terms change, so check the AWS Billing console's **Free Tier** page now and then.

## Teardown

1. Actions > **lab-destroy** (or `terraform destroy` in `infra/lab` from your laptop).
2. Bootstrap: in `infra/bootstrap/buckets.tf`, remove the state bucket's `prevent_destroy` and add `force_destroy = true`, then `terraform apply` and `terraform destroy`.

## Docs

1. [Architecture & design decisions](docs/01-architecture.md)
2. [The app](docs/02-app.md)
3. [Terraform](docs/03-terraform.md)
4. [AWS resources, one by one](docs/04-aws-resources.md)
5. [Pipelines](docs/05-pipelines.md)
6. [Free tier & costs](docs/06-free-tier-and-costs.md)
7. [Runbook](docs/07-runbook.md)
8. [Next steps & exercises](docs/08-next-steps.md)
