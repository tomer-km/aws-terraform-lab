# ---------------------------------------------------------------------------
# GitHub Actions to AWS with OIDC: no access keys stored anywhere.
#
# Each workflow job asks GitHub for a signed token that names the repository
# and either the branch, the pull request or the GitHub *environment* the job
# runs in. AWS checks that token against the trust policies below and hands
# back credentials that expire within an hour.
#
# Four roles, least privilege each:
#   ci-plan       read-only plus state locking   PRs and scheduled drift checks on main
#   ci-apply      creates the lab infrastructure jobs in the "infra" environment
#   ci-publisher  uploads release artifacts      jobs in the "app" environment
#   ci-operator   starts and stops lab instances jobs in the "app" environment
#
# Pinning trust to environments means you can add required reviewers to the
# "infra" environment in GitHub, and nothing else can reach the apply role.
# ---------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_github_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # No thumbprint needed: AWS validates GitHub's certificate with trusted root CAs.
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_oidc_provider ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  github_oidc_arn = var.create_github_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn

  repo = coalesce(var.github_oidc_repo_subject, var.github_repository)

  ci_roles = {
    plan = {
      description = "Terraform plan from pull requests and scheduled drift checks"
      subjects    = ["repo:${local.repo}:pull_request", "repo:${local.repo}:ref:refs/heads/main"]
    }
    apply = {
      description = "Terraform apply for the lab stack, from the infra environment"
      subjects    = ["repo:${local.repo}:environment:infra"]
    }
    publisher = {
      description = "Uploads app releases to the artifact bucket, from the app environment"
      subjects    = ["repo:${local.repo}:environment:app"]
    }
    operator = {
      description = "Starts and stops lab instances, from the app environment"
      subjects    = ["repo:${local.repo}:environment:app"]
    }
  }
}

data "aws_iam_policy_document" "ci_trust" {
  for_each = local.ci_roles

  statement {
    sid     = "GitHubActionsOIDC"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # The critical condition. Without it, any repository on GitHub could
    # assume this role. StringEquals (not StringLike) means exact matches only.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = each.value.subjects
    }
  }
}

resource "aws_iam_role" "ci" {
  for_each = local.ci_roles

  name                 = "${var.project}-ci-${each.key}"
  description          = each.value.description
  assume_role_policy   = data.aws_iam_policy_document.ci_trust[each.key].json
  max_session_duration = 3600
}

# ---------------------------------------------------------------------------
# Permission boundary for every role the apply role creates (the instance
# roles and the scheduler role). Effective permissions are the intersection of
# a role's policies and its boundary, so those roles can never touch IAM. That
# closes the classic escalation path: "CI creates an admin role and uses it".
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "runtime_boundary" {
  statement {
    sid         = "EverythingExceptIdentityAndAccountManagement"
    not_actions = ["iam:*", "organizations:*", "account:*"]
    resources   = ["*"]
  }
}

resource "aws_iam_policy" "runtime_boundary" {
  name        = "${var.project}-rt-boundary"
  description = "Permission boundary for runtime roles created by CI. They can never manage IAM."
  policy      = data.aws_iam_policy_document.runtime_boundary.json
}

# --- ci-plan --------------------------------------------------------------------

resource "aws_iam_role_policy_attachment" "plan_read_only" {
  role       = aws_iam_role.ci["plan"].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "plan_state_lock" {
  # plan takes the state lock, which with use_lockfile is a small object
  # next to the state file. Read-only access alone can't write it.
  statement {
    sid       = "StateLockFile"
    actions   = ["s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/*.tflock"]
  }
}

resource "aws_iam_role_policy" "plan_state_lock" {
  name   = "state-lock"
  role   = aws_iam_role.ci["plan"].id
  policy = data.aws_iam_policy_document.plan_state_lock.json
}

# --- ci-apply -------------------------------------------------------------------
# PowerUserAccess covers every service except IAM, Organizations and Account.
# The inline policy adds just enough IAM to manage the lab's runtime roles,
# and only when those roles carry the boundary above.

resource "aws_iam_role_policy_attachment" "apply_power_user" {
  role       = aws_iam_role.ci["apply"].name
  policy_arn = "arn:${local.partition}:iam::aws:policy/PowerUserAccess"
}

locals {
  runtime_role_arn             = "arn:${local.partition}:iam::${local.account_id}:role/${var.project}-rt-*"
  runtime_instance_profile_arn = "arn:${local.partition}:iam::${local.account_id}:instance-profile/${var.project}-rt-*"
}

data "aws_iam_policy_document" "apply_iam" {
  statement {
    sid       = "ReadIAM"
    actions   = ["iam:Get*", "iam:List*"]
    resources = ["*"]
  }

  statement {
    sid = "ManageRuntimeRolesOnlyWithTheBoundary"
    actions = [
      "iam:CreateRole",
      "iam:PutRolePolicy",
      "iam:DeleteRolePolicy",
      "iam:AttachRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePermissionsBoundary",
    ]
    resources = [local.runtime_role_arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.runtime_boundary.arn]
    }
  }

  statement {
    sid = "MaintainRuntimeRoles"
    actions = [
      "iam:DeleteRole",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
      "iam:UpdateAssumeRolePolicy",
      "iam:PassRole",
    ]
    resources = [local.runtime_role_arn]
  }

  statement {
    sid = "ManageRuntimeInstanceProfiles"
    actions = [
      "iam:CreateInstanceProfile",
      "iam:DeleteInstanceProfile",
      "iam:AddRoleToInstanceProfile",
      "iam:RemoveRoleFromInstanceProfile",
      "iam:TagInstanceProfile",
      "iam:UntagInstanceProfile",
    ]
    resources = [local.runtime_instance_profile_arn]
  }

  statement {
    sid       = "NeverRemoveABoundary"
    effect    = "Deny"
    actions   = ["iam:DeleteRolePermissionsBoundary"]
    resources = ["*"]
  }

  statement {
    sid    = "ProtectTheStateBucket"
    effect = "Deny"
    actions = [
      "s3:DeleteBucket",
      "s3:DeleteBucketPolicy",
      "s3:PutBucketPolicy",
      "s3:PutBucketVersioning",
      "s3:PutLifecycleConfiguration",
    ]
    resources = [aws_s3_bucket.state.arn]
  }
}

resource "aws_iam_role_policy" "apply_iam" {
  name   = "scoped-iam"
  role   = aws_iam_role.ci["apply"].id
  policy = data.aws_iam_policy_document.apply_iam.json
}

# --- ci-publisher -----------------------------------------------------------------

data "aws_iam_policy_document" "publisher" {
  statement {
    sid       = "ListReleases"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.artifacts.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["releases/*"]
    }
  }
  statement {
    sid       = "WriteReleases"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/releases/*"]
  }
  statement {
    sid       = "FindTheWebInstanceForTheSmokeTest"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "publisher" {
  name   = "publish-releases"
  role   = aws_iam_role.ci["publisher"].id
  policy = data.aws_iam_policy_document.publisher.json
}

# --- ci-operator ------------------------------------------------------------------

data "aws_iam_policy_document" "operator" {
  statement {
    sid       = "DescribeInstances"
    actions   = ["ec2:DescribeInstances"]
    resources = ["*"]
  }
  # Attribute-based access control (ABAC): only instances tagged with this
  # project can be started or stopped.
  statement {
    sid       = "StartStopLabInstancesOnly"
    actions   = ["ec2:StartInstances", "ec2:StopInstances"]
    resources = ["arn:${local.partition}:ec2:${var.region}:${local.account_id}:instance/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = [var.project]
    }
  }
}

resource "aws_iam_role_policy" "operator" {
  name   = "start-stop-lab"
  role   = aws_iam_role.ci["operator"].id
  policy = data.aws_iam_policy_document.operator.json
}
