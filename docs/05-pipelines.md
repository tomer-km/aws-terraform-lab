# Pipelines

Six workflows in `.github/workflows/`, plus Dependabot.

| Workflow | Trigger | What it does | AWS role |
| --- | --- | --- | --- |
| `app.yml` | push and PR on `app/`, `deploy/` | gofmt, vet, race tests, coverage; shellcheck and agent tests; build 4 binaries; on `main`: publish, smoke test, prune | `freelab-ci-publisher` (env `app`) |
| `terraform.yml` | push and PR on `infra/`, the agent script | fmt, validate, tflint, checkov; PR: plan as a comment; `main`: plan and apply | `-ci-plan` (PR), `-ci-apply` (env `infra`) |
| `drift.yml` | Mondays 06:17 UTC, manual | plan; fails if Terraform would change any resource | `-ci-plan` |
| `lab-power.yml` | manual | status, start or stop every lab instance | `-ci-operator` (env `app`) |
| `release-rollback.yml` | manual | list releases, or point `current.json` at an older one | `-ci-publisher` (env `app`) |
| `lab-destroy.yml` | manual, with a typed confirmation | destroy the lab stack | `-ci-apply` (env `infra`) |

## How a commit becomes a running version

```
push to main (app/ changed)
  ├─ test ───────────┐
  ├─ agent-test ─────┤
  │                  ▼
  └─ build (web, api) × (amd64, arm64), needs test
                     ▼
     publish (env: app, needs build + agent-test)
       verify checksums ▶ assume publisher role (OIDC)
       ▶ upload releases/r42-1a2b3c4/ ▶ write releases/current.json
       ▶ smoke test: poll http://<web>/version until web and api both say r42-1a2b3c4
       ▶ prune all but the newest 5 releases
```

The version is `r<run number>-<short SHA>`: sortable, unique, and traceable to a commit. Re-running a workflow keeps the same run number, so a re-run republishes the same version instead of creating a new one.

## OIDC: how GitHub gets into AWS without keys

1. A job with `permissions: id-token: write` asks GitHub for a signed JWT. Its `sub` claim describes the job, for example `repo:you/freelab:environment:app` or `repo:you/freelab:pull_request`.
2. `aws-actions/configure-aws-credentials` sends that token to STS with `AssumeRoleWithWebIdentity`.
3. STS checks the signature against the OIDC provider and the claims against the role's trust policy (`aud` must be `sts.amazonaws.com`, `sub` must match exactly).
4. The job gets credentials that expire within an hour. Nothing is stored in GitHub.

Which `sub` a job gets:

| Job runs... | `sub` claim | Trusted by |
| --- | --- | --- |
| in a GitHub environment | `repo:<repo>:environment:<name>` | apply (`infra`), publisher and operator (`app`) |
| for a pull request | `repo:<repo>:pull_request` | plan |
| on a branch, no environment | `repo:<repo>:ref:refs/heads/main` | plan (drift checks) |

**Lock the environments to `main`** (README step 4). The trust policy only sees the environment name, so the branch restriction in GitHub is what stops a workflow on another branch from using `infra`.

## Practices used, and why

- **Least-privilege `GITHUB_TOKEN`.** `permissions: contents: read` at the top of every workflow; jobs add only what they need (`id-token: write`, `pull-requests: write`).
- **Concurrency.** PR runs cancel older runs of the same PR. Applies share `terraform-lab` and never cancel, because an interrupted apply can leave a held lock and half-made changes. Publishes and rollbacks share `freelab-publish` so two writers never race on `current.json`.
- **Never move backwards.** Runs can finish out of order. The publish step compares run numbers and won't overwrite a newer pointer with an older one. Deliberate rollbacks go through `release-rollback.yml`.
- **Build once, deploy the same bytes.** Binaries are built once, uploaded as workflow artifacts, checksum-verified in the publish job and verified again on each instance.
- **Matrix builds.** Go cross-compiles, so one Linux runner builds arm64 and amd64. No QEMU or ARM runners needed.
- **Plan to a file, apply the file.** What you reviewed is exactly what runs.
- **PR plan comments** use `~~~` fences so backticks in the plan can't break the Markdown, are truncated under GitHub's 65,536-character limit, and update the previous comment instead of piling up new ones.
- **Fork safety.** PRs from forks get no OIDC token, so the plan job is skipped for them (`head.repo.full_name == github.repository`). Static checks still run.
- **Inputs through `env`.** `lab-power.yml` passes `inputs.action` as an environment variable instead of pasting `${{ }}` into the script, which prevents script injection. The same rule applies to anything user-controlled, such as PR titles and branch names.
- **`shell: bash` by default.** GitHub's implicit default shell doesn't set `pipefail`; naming `bash` does, so a failing command in a pipe fails the step.
- **`terraform_wrapper: false`.** The setup-terraform wrapper rewrites stdout, which breaks `terraform output -raw` in scripts.
- **Timeouts on every job.** The default is 6 hours of billable minutes if something hangs.
- **Drift detection ignores outputs.** A stopped instance has no public IP, so `web_url` changes every night. The drift job counts resource changes from `terraform show -json` instead of trusting `-detailed-exitcode`.

## Supply chain: one thing to tighten

Actions are referenced by major version tag (`actions/checkout@v5`). Tags can be moved, so a compromised action repository could push malicious code under the same tag; this happened to `tj-actions/changed-files` in March 2025. For production, pin to a full commit SHA with the version as a comment:

```yaml
- uses: actions/checkout@08c6903cd8c0fde910a37f88322edcfb5dd907a8 # v5.0.0
```

Dependabot understands this format and keeps the SHAs current. (Look up the real SHA on the action's releases page; the one above is only an example of the format.)

## GitHub environments

| Environment | Used by | Suggested protection |
| --- | --- | --- |
| `infra` | terraform apply, lab-destroy | main branch only; required reviewer if you want a manual gate |
| `app` | publish, rollback, lab-power | main branch only |

A required reviewer on `infra` turns every apply into "plan, wait for approval, apply". The plan output is in the job log above the approval prompt.

## Running the checks locally

```bash
make check                                   # Go fmt, vet, tests, agent tests, terraform fmt
terraform -chdir=infra/lab fmt -recursive    # fix formatting
cd infra && tflint --init --config "$PWD/.tflint.hcl" && tflint --recursive --config "$PWD/.tflint.hcl"
checkov -d infra --framework terraform       # pip install checkov
```

`act` (github.com/nektos/act) can run workflows locally in Docker, though OIDC steps won't work there.

## Interview angles

- "How do you give CI access to AWS?" OIDC with per-job roles and exact `sub` matches, never access keys in secrets.
- "How do you stop a bad deploy?" Tests and checks before merge; health checks and automatic rollback after; a one-click rollback workflow; small, frequent releases.
- "How do you keep pipelines fast?" Path filters, parallel jobs, caching (setup-go caches modules and the build cache), cancelling superseded PR runs, cross-compiling instead of emulation.
- "What's the difference between continuous delivery and deployment?" Delivery: every change is releasable and a human decides. Deployment: every change that passes goes out automatically, as the app pipeline does here. Add a reviewer to the `app` environment and it becomes delivery.
