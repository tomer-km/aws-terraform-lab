terraform {
  # 1.10+ is needed for S3 native state locking (use_lockfile) in the lab stack.
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # NOTE: bootstrap keeps LOCAL state on purpose. It creates the bucket every
  # other stack stores its state in, so it can't use that bucket yet (the
  # classic chicken-and-egg problem). terraform.tfstate is git-ignored.
  # docs/03-terraform.md shows how to move this state into the bucket later.
}
