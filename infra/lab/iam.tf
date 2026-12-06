# ---------------------------------------------------------------------------
# Runtime IAM: one role per service, each with only what that service calls.
#
# Every role here:
#   - is named ${project}-rt-*, the only names the CI apply role may create
#   - carries the permission boundary from the bootstrap stack, which the
#     apply role is required to attach (see infra/bootstrap/ci_roles.tf)
#
# Instances get credentials through the instance profile and IMDSv2. They are
# temporary, rotate automatically and never touch disk or the repository.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "ec2_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# --- web --------------------------------------------------------------------------

resource "aws_iam_role" "web" {
  name                 = "${var.project}-rt-web"
  description          = "Runtime role for the freelab web instance"
  assume_role_policy   = data.aws_iam_policy_document.ec2_trust.json
  permissions_boundary = data.aws_iam_policy.runtime_boundary.arn
}

# Session Manager: a shell on the instance with no SSH port open and every
# session logged in CloudTrail.
resource "aws_iam_role_policy_attachment" "web_ssm" {
  role       = aws_iam_role.web.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# The CloudWatch agent ships the log files. This AWS managed policy is broader
# than needed (it covers metrics too). In production, write a customer managed
# policy scoped to the log group's ARN instead.
resource "aws_iam_role_policy_attachment" "web_cloudwatch_agent" {
  role       = aws_iam_role.web.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/CloudWatchAgentServerPolicy"
}

data "aws_iam_policy_document" "web" {
  statement {
    sid       = "DownloadReleases"
    actions   = ["s3:GetObject"]
    resources = ["${data.aws_s3_bucket.artifacts.arn}/releases/*"]
  }

  statement {
    sid       = "ReadTheBanner"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.banner.arn]
  }
}

resource "aws_iam_role_policy" "web" {
  name   = "web"
  role   = aws_iam_role.web.id
  policy = data.aws_iam_policy_document.web.json
}

resource "aws_iam_instance_profile" "web" {
  name = "${var.project}-rt-web"
  role = aws_iam_role.web.name
}

# --- api --------------------------------------------------------------------------
# No Session Manager or CloudWatch agent here: the private subnet has no route
# to those services (that would need paid interface endpoints or a NAT
# gateway). Use EC2 Instance Connect Endpoint for a shell instead.

resource "aws_iam_role" "api" {
  name                 = "${var.project}-rt-api"
  description          = "Runtime role for the freelab API instances"
  assume_role_policy   = data.aws_iam_policy_document.ec2_trust.json
  permissions_boundary = data.aws_iam_policy.runtime_boundary.arn
}

data "aws_iam_policy_document" "api" {
  statement {
    sid       = "DownloadReleases"
    actions   = ["s3:GetObject"]
    resources = ["${data.aws_s3_bucket.artifacts.arn}/releases/*"]
  }

  # Only the item-level actions the app uses, on this one table.
  statement {
    sid = "NotesTable"
    actions = [
      "dynamodb:DescribeTable",
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:DeleteItem",
      "dynamodb:Query",
      "dynamodb:Scan",
    ]
    resources = [aws_dynamodb_table.notes.arn]
  }
}

resource "aws_iam_role_policy" "api" {
  name   = "api"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
}

resource "aws_iam_instance_profile" "api" {
  name = "${var.project}-rt-api"
  role = aws_iam_role.api.name
}

# --- EventBridge Scheduler ----------------------------------------------------------

data "aws_iam_policy_document" "scheduler_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }

    # Confused deputy protection: only schedules in this account may use the role.
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  count = var.nightly_stop_enabled ? 1 : 0

  name                 = "${var.project}-rt-scheduler"
  description          = "Lets EventBridge Scheduler stop the lab instances"
  assume_role_policy   = data.aws_iam_policy_document.scheduler_trust.json
  permissions_boundary = data.aws_iam_policy.runtime_boundary.arn
}

data "aws_iam_policy_document" "scheduler" {
  # ABAC: the schedule can only stop instances tagged with this project.
  statement {
    sid       = "StopLabInstances"
    actions   = ["ec2:StopInstances"]
    resources = ["arn:${local.partition}:ec2:${var.region}:${local.account_id}:instance/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = [var.project]
    }
  }
}

resource "aws_iam_role_policy" "scheduler" {
  count = var.nightly_stop_enabled ? 1 : 0

  name   = "stop-instances"
  role   = aws_iam_role.scheduler[0].id
  policy = data.aws_iam_policy_document.scheduler.json
}
