# ---------------------------------------------------------------------------
# EC2: one public web instance and 1 to 3 private API instances.
#
# Both tiers boot plain Amazon Linux 2023 and configure themselves from user
# data (templates/user_data.sh.tftpl): a systemd unit for the service, plus the
# deploy agent and its timer. The binaries are NOT baked in. The agent pulls
# whatever release CI last published, so infrastructure changes and app
# releases are independent: a new commit never needs terraform apply.
# ---------------------------------------------------------------------------

locals {
  # Spread API instances across the AZs and give each a fixed private IP from
  # its subnet's reserved range (see aws_ec2_subnet_cidr_reservation below).
  # The web tier's API_URLS is then known at plan time, so replacing an API
  # instance never forces the web instance to be replaced too. (Production
  # would use a load balancer or service discovery, both of which cost money.)
  api_reserved_cidrs = { for i, az in local.azs : az => cidrsubnet(cidrsubnet(var.vpc_cidr, 8, 10 + i), 4, 1) }
  api_nodes = [
    for i in range(var.api_instance_count) : {
      name = "${var.project}-api-${i + 1}"
      az   = local.azs[i % length(local.azs)]
      ip   = cidrhost(local.api_reserved_cidrs[local.azs[i % length(local.azs)]], floor(i / length(local.azs)))
    }
  ]
  api_port = 8081
  web_port = 80

  agent_script = file("${path.module}/../../deploy/freelab-agent.sh")

  common_user_data = {
    bucket       = data.aws_s3_bucket.artifacts.bucket
    region       = var.region
    poll_seconds = var.deploy_poll_seconds
    agent_script = local.agent_script
    log_group    = aws_cloudwatch_log_group.web.name
  }

  free_tier_ok = var.allow_non_free_tier_instance || contains(data.aws_ec2_instance_types.free_tier.instance_types, local.instance_type)
  free_tier_message = join(" ", [
    "Instance type ${local.instance_type} is not free tier eligible for this account.",
    "Eligible types: ${join(", ", data.aws_ec2_instance_types.free_tier.instance_types)}.",
    "Pick one of those, or set allow_non_free_tier_instance = true if you accept the cost.",
  ])
}

# A subnet CIDR reservation of type "explicit" stops AWS from auto-assigning
# these addresses to anything else (such as the Instance Connect Endpoint's
# network interface), so the fixed IPs are always free when an API instance
# is created or replaced. Reservations are free.
resource "aws_ec2_subnet_cidr_reservation" "api" {
  for_each = local.api_reserved_cidrs

  subnet_id        = aws_subnet.private[each.key].id
  cidr_block       = each.value
  reservation_type = "explicit"
  description      = "Fixed private IPs for the freelab API instances"
}

resource "aws_instance" "api" {
  #checkov:skip=CKV_AWS_126:Detailed monitoring costs money. Basic 5-minute metrics are free.
  #checkov:skip=CKV_AWS_135:Free tier instance types are EBS-optimized by default where supported.
  count = var.api_instance_count

  ami                         = data.aws_ami.al2023.id
  instance_type               = local.instance_type
  subnet_id                   = aws_subnet.private[local.api_nodes[count.index].az].id
  private_ip                  = local.api_nodes[count.index].ip
  vpc_security_group_ids      = [aws_security_group.api.id]
  iam_instance_profile        = aws_iam_instance_profile.api.name
  associate_public_ip_address = false
  monitoring                  = false

  # Free tier guardrail 2: "unlimited" credit mode can bill for CPU bursts
  # beyond the baseline. "standard" throttles instead and never charges extra.
  dynamic "credit_specification" {
    for_each = local.burstable ? [1] : []
    content {
      cpu_credits = "standard"
    }
  }

  # IMDSv2 only. A hop limit of 1 keeps the credentials away from containers
  # and from anything an SSRF bug might make the instance forward.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true # the AWS managed aws/ebs key costs nothing
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/user_data.sh.tftpl", merge(local.common_user_data, {
    service     = "api"
    port        = local.api_port
    ship_logs   = false
    disable_ssm = true
    env = {
      PORT       = local.api_port
      TABLE_NAME = aws_dynamodb_table.notes.name
      AWS_REGION = var.region
    }
  }))
  # Changing user data replaces the instance (immutable infrastructure).
  # The new instance pulls the current release on boot.
  user_data_replace_on_change = true

  lifecycle {
    # A newer AMI shows up every few weeks. Without this, every plan after
    # that would want to replace the instances. Roll AMIs deliberately with:
    #   terraform apply -replace='aws_instance.api[0]'
    ignore_changes = [ami]

    precondition {
      condition     = local.free_tier_ok
      error_message = local.free_tier_message
    }
  }

  tags = {
    Name    = local.api_nodes[count.index].name
    Service = "api"
  }

  # Without this, Terraform could start the instance before its gateway
  # endpoint routes exist, and the first deploy attempt would fail.
  depends_on = [
    aws_vpc_endpoint.s3,
    aws_vpc_endpoint.dynamodb,
    aws_route_table_association.private,
    aws_ec2_subnet_cidr_reservation.api,
  ]
}

resource "aws_instance" "web" {
  #checkov:skip=CKV_AWS_88:The web tier is the public entry point. A load balancer would remove the public IP but costs money.
  #checkov:skip=CKV_AWS_126:Detailed monitoring costs money. Basic 5-minute metrics are free.
  #checkov:skip=CKV_AWS_135:Free tier instance types are EBS-optimized by default where supported.
  ami                         = data.aws_ami.al2023.id
  instance_type               = local.instance_type
  subnet_id                   = aws_subnet.public[local.azs[0]].id
  vpc_security_group_ids      = [aws_security_group.web.id]
  iam_instance_profile        = aws_iam_instance_profile.web.name
  associate_public_ip_address = true
  monitoring                  = false

  dynamic "credit_specification" {
    for_each = local.burstable ? [1] : []
    content {
      cpu_credits = "standard"
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = true
  }

  user_data = templatefile("${path.module}/templates/user_data.sh.tftpl", merge(local.common_user_data, {
    service     = "web"
    port        = local.web_port
    ship_logs   = true
    disable_ssm = false
    env = {
      PORT         = local.web_port
      API_URLS     = join(",", [for n in local.api_nodes : "http://${n.ip}:${local.api_port}"])
      BANNER_PARAM = aws_ssm_parameter.banner.name
      AWS_REGION   = var.region
    }
  }))
  user_data_replace_on_change = true

  lifecycle {
    ignore_changes = [ami]

    precondition {
      condition     = local.free_tier_ok
      error_message = local.free_tier_message
    }
  }

  tags = {
    Name    = "${var.project}-web"
    Service = "web"
  }

  depends_on = [aws_route.public_internet, aws_route_table_association.public]
}
