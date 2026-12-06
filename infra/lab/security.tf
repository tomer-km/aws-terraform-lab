# ---------------------------------------------------------------------------
# Security groups: one per role, rules reference other groups instead of IP
# ranges wherever possible ("allow 8081 from the web tier", not "from
# 10.42.0.0/16"). Rules are separate resources (aws_vpc_security_group_*_rule),
# the current best practice: each rule has its own ID, tags and lifecycle, and
# you can't accidentally mix inline and standalone rules.
#
# Security groups are stateful, so return traffic is always allowed and only
# the direction that opens the connection needs a rule.
#
# Not filtered by security groups at all: the Amazon DNS resolver, instance
# metadata (169.254.169.254) and the Amazon Time Sync Service (169.254.169.123).
# ---------------------------------------------------------------------------

resource "aws_security_group" "web" {
  name        = "${var.project}-web"
  description = "Public web tier"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project}-web"
  }
}

resource "aws_security_group" "api" {
  name        = "${var.project}-api"
  description = "Private API tier"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project}-api"
  }
}

resource "aws_security_group" "eice" {
  count = var.enable_instance_connect_endpoint ? 1 : 0

  name        = "${var.project}-eice"
  description = "EC2 Instance Connect Endpoint"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project}-eice"
  }
}

# --- web --------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "web_http" {
  #checkov:skip=CKV_AWS_260:The lab serves a public web page on port 80. Restrict it with allowed_http_cidrs.
  for_each = toset(var.allowed_http_cidrs)

  security_group_id = aws_security_group.web.id
  description       = "HTTP from allowed networks"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
  cidr_ipv4         = each.value
}

# HTTPS out to AWS APIs (S3, SSM, CloudWatch Logs) and the package repositories.
resource "aws_vpc_security_group_egress_rule" "web_https" {
  security_group_id = aws_security_group.web.id
  description       = "HTTPS to AWS APIs and package repositories"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "web_to_api" {
  security_group_id            = aws_security_group.web.id
  description                  = "Web tier calls the API tier"
  ip_protocol                  = "tcp"
  from_port                    = 8081
  to_port                      = 8081
  referenced_security_group_id = aws_security_group.api.id
}

# --- api --------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "api_from_web" {
  security_group_id            = aws_security_group.api.id
  description                  = "API traffic from the web tier only"
  ip_protocol                  = "tcp"
  from_port                    = 8081
  to_port                      = 8081
  referenced_security_group_id = aws_security_group.web.id
}

resource "aws_vpc_security_group_ingress_rule" "api_ssh_from_eice" {
  count = var.enable_instance_connect_endpoint ? 1 : 0

  security_group_id            = aws_security_group.api.id
  description                  = "SSH through EC2 Instance Connect Endpoint only"
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.eice[0].id
}

# The API tier may only talk to S3 and DynamoDB, through the gateway endpoints.
# Managed prefix lists hold the services' IP ranges and AWS keeps them current.
resource "aws_vpc_security_group_egress_rule" "api_to_s3" {
  security_group_id = aws_security_group.api.id
  description       = "HTTPS to S3 through the gateway endpoint"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
}

resource "aws_vpc_security_group_egress_rule" "api_to_dynamodb" {
  security_group_id = aws_security_group.api.id
  description       = "HTTPS to DynamoDB through the gateway endpoint"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = aws_vpc_endpoint.dynamodb.prefix_list_id
}

# --- EC2 Instance Connect Endpoint ------------------------------------------------

resource "aws_vpc_security_group_egress_rule" "eice_ssh_to_api" {
  count = var.enable_instance_connect_endpoint ? 1 : 0

  security_group_id            = aws_security_group.eice[0].id
  description                  = "SSH to the API tier"
  ip_protocol                  = "tcp"
  from_port                    = 22
  to_port                      = 22
  referenced_security_group_id = aws_security_group.api.id
}
