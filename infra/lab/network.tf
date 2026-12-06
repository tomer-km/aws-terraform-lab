# ---------------------------------------------------------------------------
# Network: one VPC, a public and a private subnet in each of two AZs.
#
# Free tier design choice: NO NAT gateway. A NAT gateway costs money every hour
# plus per GB. The private subnets reach S3 and DynamoDB through gateway VPC
# endpoints instead, which are free. That is all the API instance needs: its
# binary comes from S3, its data lives in DynamoDB, and Amazon Linux package
# repositories are hosted in S3 too.
# ---------------------------------------------------------------------------

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${var.project}-vpc"
  }
}

# Best practice: the default security group allows all traffic between its
# members. Managing it with no rules locks it down, so nothing that lands in
# it by accident is exposed.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project}-default-deny-all"
  }
}

resource "aws_subnet" "public" {
  for_each = { for i, az in local.azs : az => cidrsubnet(var.vpc_cidr, 8, i) }

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value

  # Instances get a public IP only when they ask for one (only the web tier does).
  map_public_ip_on_launch = false

  tags = {
    Name = "${var.project}-public-${each.key}"
    Tier = "public"
  }
}

resource "aws_subnet" "private" {
  for_each = { for i, az in local.azs : az => cidrsubnet(var.vpc_cidr, 8, 10 + i) }

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value

  tags = {
    Name = "${var.project}-private-${each.key}"
    Tier = "private"
  }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project}-igw"
  }
}

# Public route table: a default route to the internet gateway.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project}-public"
  }
}

resource "aws_route" "public_internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.main.id
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# Private route table: no default route at all. Only the gateway endpoints
# below add routes, through managed prefix lists.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${var.project}-private"
  }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

# ---------------------------------------------------------------------------
# Gateway endpoints (free). Endpoint policies are a second layer of control:
# even with IAM permissions, traffic through this endpoint can only reach the
# listed resources. That blocks data exfiltration to someone else's bucket.
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "s3_endpoint" {
  statement {
    sid       = "ReleaseArtifacts"
    actions   = ["s3:GetObject"]
    resources = ["${data.aws_s3_bucket.artifacts.arn}/releases/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }

  statement {
    sid       = "AmazonLinuxPackageRepositories"
    actions   = ["s3:GetObject"]
    resources = ["arn:${local.partition}:s3:::al2023-repos-${var.region}-*/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]
  policy            = data.aws_iam_policy_document.s3_endpoint.json

  tags = {
    Name = "${var.project}-s3"
  }
}

data "aws_iam_policy_document" "dynamodb_endpoint" {
  statement {
    sid       = "NotesTableOnly"
    actions   = ["dynamodb:*"]
    resources = [aws_dynamodb_table.notes.arn]

    principals {
      type        = "*"
      identifiers = ["*"]
    }
  }
}

resource "aws_vpc_endpoint" "dynamodb" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.dynamodb"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]
  policy            = data.aws_iam_policy_document.dynamodb_endpoint.json

  tags = {
    Name = "${var.project}-dynamodb"
  }
}

# ---------------------------------------------------------------------------
# EC2 Instance Connect Endpoint: SSH into the private API instance with no
# bastion host, no public IP and no long-lived SSH keys. AWS pushes a one-time
# key that is valid for 60 seconds. There's no extra charge for the endpoint.
#   aws ec2-instance-connect ssh --instance-id <id> --connection-type eice
# ---------------------------------------------------------------------------
resource "aws_ec2_instance_connect_endpoint" "main" {
  count = var.enable_instance_connect_endpoint ? 1 : 0

  subnet_id          = aws_subnet.private[local.azs[0]].id
  security_group_ids = [aws_security_group.eice[0].id]
  preserve_client_ip = false

  tags = {
    Name = "${var.project}-eice"
  }

  # Create the reservation first so the endpoint can't take an API instance's fixed IP.
  depends_on = [aws_ec2_subnet_cidr_reservation.api]
}
