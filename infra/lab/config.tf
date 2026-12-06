# ---------------------------------------------------------------------------
# Runtime configuration in SSM Parameter Store.
#
# The web tier re-reads this parameter every minute, so changing the banner is
# a config change with no deploy and no restart:
#   aws ssm put-parameter --name /freelab/web/banner --value "Hello" --overwrite
#
# Standard parameters with standard throughput are free. SecureString
# parameters (for secrets) are also free with the AWS managed aws/ssm key.
# ---------------------------------------------------------------------------

resource "aws_ssm_parameter" "banner" {
  name        = "/${var.project}/web/banner"
  description = "Banner shown on the freelab home page"
  type        = "String"
  tier        = "Standard"
  value       = var.banner_message

  # Terraform sets the first value; after that the parameter belongs to
  # whoever operates the app. Without this, every apply would revert edits.
  lifecycle {
    ignore_changes = [value]
  }
}
