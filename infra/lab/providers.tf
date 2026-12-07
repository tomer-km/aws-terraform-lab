provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project     = var.project
      Environment = "lab"
      Stack       = "lab"
      ManagedBy   = "terraform"
      Repository  = var.github_repository
      Owner       = "tomer-km"
    }
  }
}
