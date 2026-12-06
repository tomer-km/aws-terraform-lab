terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # Partial backend configuration. Backend blocks can't use variables, so the
  # bucket, key and Region come from -backend-config flags (in the workflows)
  # or from backend.hcl when you run Terraform locally.
  backend "s3" {
    encrypt = true

    # S3 native state locking (Terraform 1.10+); no DynamoDB lock table needed.
    use_lockfile = true
  }
}
