data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

# ---------------------------------------------------------------------------
# Free tier guardrail 1: ask EC2 which instance types are free tier eligible
# for THIS account. New accounts on the free plan (created after 15 July 2025)
# and older accounts on the legacy 12-month free tier get different lists.
# ---------------------------------------------------------------------------
data "aws_ec2_instance_types" "free_tier" {
  filter {
    name   = "free-tier-eligible"
    values = ["true"]
  }
}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  # Graviton (ARM) first: the cheapest per hour, and the app ships ARM builds.
  preferred_instance_types = ["t4g.micro", "t3.micro", "t2.micro", "t4g.small", "t3.small"]
  eligible_preferred       = [for t in local.preferred_instance_types : t if contains(data.aws_ec2_instance_types.free_tier.instance_types, t)]
  instance_type            = coalesce(var.instance_type, try(local.eligible_preferred[0], "t3.micro"))
  burstable                = startswith(local.instance_type, "t")
}

data "aws_ec2_instance_type" "selected" {
  instance_type = local.instance_type
}

# Not every instance type exists in every AZ, so only use AZs that offer it.
data "aws_ec2_instance_type_offerings" "selected" {
  location_type = "availability-zone"

  filter {
    name   = "instance-type"
    values = [local.instance_type]
  }
}

locals {
  arch          = contains(data.aws_ec2_instance_type.selected.supported_architectures, "arm64") ? "arm64" : "x86_64"
  supported_azs = [for az in sort(data.aws_availability_zones.available.names) : az if contains(data.aws_ec2_instance_type_offerings.selected.locations, az)]
  azs           = slice(local.supported_azs, 0, min(2, length(local.supported_azs)))
}

# Amazon Linux 2023, the newest image for the chosen CPU architecture.
# Instances ignore later AMI changes (see compute.tf), so a new AMI release
# never replaces running instances by surprise.
data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-*-${local.arch}"]
  }
  filter {
    name   = "architecture"
    values = [local.arch]
  }
  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Created by the bootstrap stack. Looking them up here makes plan fail with a
# clear error if bootstrap hasn't been applied yet.
data "aws_s3_bucket" "artifacts" {
  bucket = "${var.project}-artifacts-${local.account_id}-${var.region}"
}

data "aws_iam_policy" "runtime_boundary" {
  name = "${var.project}-rt-boundary"
}
