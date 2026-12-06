# Terraform

## Two stacks

| | `infra/bootstrap` | `infra/lab` |
| --- | --- | --- |
| Holds | State bucket, artifact bucket, GitHub OIDC provider, CI roles, permission boundary, budget | VPC, subnets, endpoints, security groups, runtime IAM, EC2, DynamoDB, SSM, CloudWatch, SNS, Scheduler |
| Applied by | You, from your laptop, once | CI, on every push to `main` |
| State | Local file (move it to S3 afterwards, see below) | S3, `lab/terraform.tfstate`, with S3 native locking |
| Changes | Rarely | Often |

Why split: CI needs the state bucket and its roles before it can run Terraform at all (the chicken-and-egg problem). The split also limits blast radius. The apply role can't modify its own roles or the state bucket, and a bad lab change can't take down the pipeline that would fix it.

Splitting state by lifecycle and ownership is the general rule. Real setups often go further: network, data, compute and per-service stacks, each with its own state, wired together with `terraform_remote_state` or, better, data source lookups by name or tag (which is what `infra/lab/data.tf` does with the artifact bucket and the boundary policy).

## State

```hcl
backend "s3" {
  encrypt      = true
  use_lockfile = true
}
```

- **Partial backend configuration.** Backend blocks can't use variables, so the bucket, key and Region come from `-backend-config` flags in the workflows, or `backend.hcl` locally. One codebase, any account.
- **S3 native locking (`use_lockfile`).** Since Terraform 1.10, the lock is a `.tflock` object created with an S3 conditional write next to the state file. No DynamoDB lock table needed; the DynamoDB option is deprecated. That's why the plan role has `s3:PutObject` on `*.tflock` and nothing else.
- **Versioned, encrypted, private bucket** with `prevent_destroy`. Versioning is your undo button for a corrupted state: download the previous version and push it with `terraform state push`.
- **Never commit state.** It contains every attribute of every resource, sometimes secrets. `.gitignore` covers it.

### Moving the bootstrap state into S3

Once bootstrap is applied, its state can live in the bucket it created. Add to `infra/bootstrap/versions.tf`:

```hcl
  backend "s3" {
    encrypt      = true
    use_lockfile = true
  }
```

Then:

```bash
cd infra/bootstrap
terraform init -migrate-state \
  -backend-config="bucket=$(terraform output -raw state_bucket)" \
  -backend-config="key=bootstrap/terraform.tfstate" \
  -backend-config="region=<region>"
```

Answer `yes` to copy the state, then delete the local `terraform.tfstate*` files. Keep in mind that bootstrap now depends on a bucket it manages, so destroying bootstrap means migrating back to local first (`terraform init -migrate-state` after removing the backend block).

## The lock file

Run `terraform init` in each stack once and commit `.terraform.lock.hcl`. It pins exact provider versions and their checksums, so CI and your laptop use the same provider build. To include checksums for every platform you use:

```bash
terraform providers lock -platform=linux_amd64 -platform=darwin_arm64 -platform=windows_amd64
```

Dependabot proposes provider upgrades as PRs that update the lock file.

## Techniques used, and where

| Technique | Where | Why |
| --- | --- | --- |
| `default_tags` | both `providers.tf` | Every resource gets Project, Environment, ManagedBy and Repository tags. Tags drive cost reports and ABAC. |
| Variable `validation` | `variables.tf` | Reject bad input at plan time with a clear message (CIDRs, email, ranges). |
| `precondition` | `compute.tf` | Fail the plan if the instance type isn't free tier eligible. Preconditions can check data source results; validations can't. |
| `check` blocks | `checks.tf` | Warnings that don't block: EBS over 30 GB, instance hours over 750, the site open to the world. |
| Data sources for discovery | `data.tf` | Free tier eligible types, instance architecture, AZs that offer the type, the latest AL2023 AMI, bootstrap resources by name. |
| `for_each` over maps with static keys | subnets, alarms, bucket settings | Stable addresses: removing one item doesn't shift the others, unlike `count`. |
| `count` for on/off and identical copies | EICE, scheduler, API instances | `count = var.enabled ? 1 : 0` is the idiom for optional resources. |
| `dynamic` blocks | `credit_specification` | Only add the block for burstable (t-family) types. |
| `lifecycle.ignore_changes` | AMI, SSM parameter value | Don't fight changes you want to make elsewhere (AMI rolls, operator edits). |
| `lifecycle.prevent_destroy` | state bucket | A plan that would delete it fails. |
| `user_data_replace_on_change` | instances | Immutable infrastructure: new bootstrap script, new instance. |
| `templatefile()` | user data | Render a script with variables, loops and conditionals. |
| Separate rule resources | security groups | `aws_vpc_security_group_ingress_rule` and egress rule, the current best practice. |
| `aws_iam_policy_document` | everywhere IAM appears | Policies as HCL: validated, composable, no JSON string escaping. |

## Gotchas worth knowing

- **`count` vs `for_each` addresses.** With `count`, deleting element 0 renumbers everything after it and Terraform wants to replace them. Use `for_each` with meaningful keys unless the copies are truly identical.
- **Unknown values in `for_each` keys.** Keys must be known at plan time. Values can be unknown. That's why the alarm map is keyed by `"web"`, `"api-1"` and not by instance ID.
- **The default security group** allows all traffic between members. `aws_default_security_group` with no rules empties it.
- **Removing the default egress rule.** AWS adds allow-all egress to every new security group; Terraform's `aws_security_group` removes it, so you must define egress explicitly (done here).
- **AMI data sources with `most_recent`** change every few weeks. Without `ignore_changes = [ami]`, plans want to replace instances out of the blue. Roll AMIs on purpose with `terraform apply -replace='aws_instance.web'`.
- **SNS email subscriptions** stay "pending confirmation" until someone clicks the link. Terraform can't confirm them for you.
- **`terraform fmt` alignment.** fmt aligns `=` in consecutive attribute lines. CI runs `fmt -check`, so run `terraform fmt -recursive infra` before pushing.

## Static checks in CI

- `terraform fmt -check -recursive`: formatting.
- `terraform validate` with `init -backend=false`: syntax, types and references, no credentials needed.
- **tflint** (`infra/.tflint.hcl`): unused variables and locals, missing types and version constraints, naming conventions.
- **checkov**: security misconfigurations. It runs with `soft_fail`, and each deliberate exception is a `#checkov:skip=<ID>:<reason>` comment inside the resource, so the reasoning lives next to the code. Reviewers see exactly what was accepted and why.

## Best practices checklist

- Pin `required_version` and provider versions (`~> 6.0`), and commit the lock file.
- Plan to a file and apply that exact file in CI (`plan -out=tfplan`, `apply tfplan`).
- Small state files split by lifecycle; never one giant state.
- No secrets in variables or state where avoidable. Use SSM SecureString or Secrets Manager and read at runtime.
- Name things predictably (`<project>-<purpose>`), tag everything.
- Prefer data source lookups over hard-coded IDs.
- Review every plan that shows a replace (`-/+`) or delete. On critical resources, add `prevent_destroy`.
- Use `moved` blocks to rename or restructure resources without destroying them, and `import` blocks to adopt existing ones.

## Interview angles

- "How do you handle state locking and why?" Two concurrent applies could corrupt state or create duplicates. S3 native locking or a DynamoDB table; explain `force-unlock` and when it's safe.
- "How do you structure Terraform for multiple environments?" Directories per environment calling shared modules (explicit, easy to diff) versus workspaces (same code, different state; easy to apply to the wrong one). Most teams prefer directories or Terragrunt for real environments.
- "Someone changed a resource in the console. Now what?" Drift detection (the weekly workflow), then either revert by applying, or adopt the change in code. `terraform plan -refresh-only` shows drift without proposing changes.
- "How do you refactor without destroying resources?" `moved` blocks, or `terraform state mv` for older versions.
