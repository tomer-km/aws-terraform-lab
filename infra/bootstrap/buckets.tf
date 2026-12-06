data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  # Bucket names are global across all AWS accounts. Including the account ID
  # and Region makes collisions practically impossible, and lets the
  # workflows compute the names instead of storing them anywhere.
  state_bucket    = "${var.project}-tfstate-${local.account_id}-${var.region}"
  artifact_bucket = "${var.project}-artifacts-${local.account_id}-${var.region}"

  # Controls both buckets share. for_each over a map with static keys: the
  # values (bucket IDs) can be unknown at plan time, the keys can't.
  buckets = {
    state     = aws_s3_bucket.state.id
    artifacts = aws_s3_bucket.artifacts.id
  }
}

# ---------------------------------------------------------------------------
# Terraform state bucket.
# Versioning lets you restore an earlier state after a bad apply.
# prevent_destroy blocks any plan that would delete it.
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "state" {
  bucket = local.state_bucket

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"
    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 90
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

# ---------------------------------------------------------------------------
# Release artifact bucket. CI uploads binaries under releases/<version>/ and
# then rewrites releases/current.json, which the instances poll.
# force_destroy is fine here: everything in it can be rebuilt from Git.
# Free tier: a release is about 30 MB (two services, two CPU architectures),
# and the pipeline keeps only the newest five.
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "artifacts" {
  bucket        = local.artifact_bucket
  force_destroy = true
}

resource "aws_s3_bucket_lifecycle_configuration" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id

  rule {
    id     = "expire-overwritten-pointers"
    status = "Enabled"
    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 7
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

# --- Controls shared by both buckets -----------------------------------------

resource "aws_s3_bucket_versioning" "this" {
  for_each = local.buckets
  bucket   = each.value

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this" {
  for_each = local.buckets
  bucket   = each.value

  rule {
    apply_server_side_encryption_by_default {
      # SSE-S3 is free. SSE-KMS with a customer managed key adds key-level
      # access control and audit, at about 1 USD per key per month.
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "this" {
  for_each = local.buckets
  bucket   = each.value

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "this" {
  for_each = local.buckets
  bucket   = each.value

  rule {
    object_ownership = "BucketOwnerEnforced" # ACLs off; IAM and bucket policies decide access
  }
}

data "aws_iam_policy_document" "tls_only" {
  for_each = local.buckets

  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      "arn:${local.partition}:s3:::${each.value}",
      "arn:${local.partition}:s3:::${each.value}/*",
    ]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "this" {
  for_each = local.buckets
  bucket   = each.value
  policy   = data.aws_iam_policy_document.tls_only[each.key].json

  # The public access block must exist first, or AWS may reject the policy.
  depends_on = [aws_s3_bucket_public_access_block.this]
}
