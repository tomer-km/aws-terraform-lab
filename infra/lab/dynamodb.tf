# ---------------------------------------------------------------------------
# DynamoDB: the notes table.
#
# Free tier: provisioned capacity, because the always-free allowance is 25 read
# and 25 write capacity units plus 25 GB per account. On-demand mode bills per
# request instead, which is cheap but not part of that allowance.
# ---------------------------------------------------------------------------

resource "aws_dynamodb_table" "notes" {
  #checkov:skip=CKV_AWS_28:Point-in-time recovery is billed per GB. Lab data is disposable.
  #checkov:skip=CKV_AWS_119:A customer managed KMS key costs money. The default AWS owned key still encrypts at rest.
  name           = "${var.project}-notes"
  billing_mode   = "PROVISIONED"
  read_capacity  = var.dynamodb_capacity_units
  write_capacity = var.dynamodb_capacity_units
  hash_key       = "id"

  attribute {
    name = "id"
    type = "S"
  }

  # Production settings, off here so `terraform destroy` is free and instant:
  #   point_in_time_recovery { enabled = true }   continuous backups, 35 days
  #   deletion_protection_enabled = true           blocks accidental deletes
  point_in_time_recovery {
    enabled = false
  }
  deletion_protection_enabled = false

  # Leaving server_side_encryption out keeps the default AWS owned key, which is
  # free. Setting enabled = true without a key ARN switches to the AWS managed
  # aws/dynamodb KMS key, which bills for KMS requests.

  tags = {
    Name = "${var.project}-notes"
  }
}
