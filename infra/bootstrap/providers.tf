provider "aws" {
  region = var.region

  # Best practice: tag everything from one place. Tags drive cost allocation,
  # ownership and the IAM conditions used by the lab-operator role.
  default_tags {
    tags = {
      Project    = var.project
      Stack      = "bootstrap"
      ManagedBy  = "terraform"
      Repository = var.github_repository
    }
  }
}
