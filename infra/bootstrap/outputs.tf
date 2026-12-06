output "github_repository_variables" {
  description = "Create these in GitHub: Settings > Secrets and variables > Actions > Variables. They aren't secrets; no secrets are needed at all."
  value = {
    AWS_ACCOUNT_ID = local.account_id
    AWS_REGION     = var.region
    ALERT_EMAIL    = var.alert_email
  }
}

output "state_bucket" {
  description = "Bucket holding the lab stack's Terraform state."
  value       = aws_s3_bucket.state.bucket
}

output "artifact_bucket" {
  description = "Bucket holding app releases."
  value       = aws_s3_bucket.artifacts.bucket
}

output "ci_role_arns" {
  description = "Roles the GitHub workflows assume."
  value       = { for name, role in aws_iam_role.ci : name => role.arn }
}

output "runtime_boundary_arn" {
  description = "Permission boundary attached to every role the lab stack creates."
  value       = aws_iam_policy.runtime_boundary.arn
}

output "local_lab_init_command" {
  description = "Run this in infra/lab to work with the lab stack from your laptop."
  value       = "terraform init -backend-config=\"bucket=${aws_s3_bucket.state.bucket}\" -backend-config=\"key=lab/terraform.tfstate\" -backend-config=\"region=${var.region}\""
}
