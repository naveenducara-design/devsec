# Single-node k3s "cloud production" cluster on EC2.
# Hardening: ZERO inbound ports (no SSH, no public API/app): admin + app access via SSM port forwarding,
# IMDSv2 required with hop limit 1 (pods cannot steal the instance role), encrypted gp3,
# egress limited to 80/443, instance role = SSM core only, k3s secrets encryption at rest.

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# ---------------- network ----------------
resource "aws_vpc" "k3s" {
  cidr_block           = "10.20.0.0/16" # must NOT overlap k3s pods (10.42/16) or services (10.43/16)
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "k3s-vpc" }
}

# Lock down the VPC's default SG (no rules = deny all) so nothing accidentally uses it.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.k3s.id
}

resource "aws_internet_gateway" "k3s" {
  vpc_id = aws_vpc.k3s.id
  # Replace (detach + delete) together with the VPC. An in-place move deadlocks: the provider
  # waits to delete the old VPC while the IGW is still attached to it.
  lifecycle {
    replace_triggered_by = [aws_vpc.k3s.id]
  }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.k3s.id
  cidr_block              = "10.20.1.0/24"
  map_public_ip_on_launch = false # the EIP is the only public address
  tags                    = { Name = "k3s-public" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.k3s.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.k3s.id
  }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_security_group" "k3s" {
  name        = "k3s-node"
  description = "k3s node: no inbound at all (access via SSM), web-only egress"
  vpc_id      = aws_vpc.k3s.id

  # Intentionally NO ingress rules. kubectl and the app are reached through
  # SSM port forwarding (scripts/aws-tunnel.sh): identity-based, logged, IP-independent.
  egress {
    description = "HTTPS out: GHCR, GitHub, Sigstore, SSM, k3s/Argo downloads"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    description = "HTTP out: OS package mirrors"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_eip" "k3s" {
  domain = "vpc"
  tags   = { Name = "k3s-eip" }
}

# ---------------- instance identity: SSM only ----------------
data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "k3s" {
  name               = "k3s-node"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.k3s.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "k3s" {
  name = "k3s-node"
  role = aws_iam_role.k3s.name
}

# ---------------- the node ----------------
resource "aws_instance" "k3s" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  vpc_security_group_ids = [aws_security_group.k3s.id]
  iam_instance_profile   = aws_iam_instance_profile.k3s.name
  ebs_optimized          = true
  monitoring             = true

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1          # containers can't reach IMDS
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = 20
    encrypted             = true
    delete_on_termination = true
  }

  user_data_replace_on_change = true
  user_data = templatefile("${path.module}/user-data.sh.tftpl", {
    k3s_version    = var.k3s_version
    argocd_version = var.argocd_version
    public_ip      = aws_eip.k3s.public_ip
    git_repo_url   = var.git_repo_url
  })

  tags = { Name = "k3s-node" }

  lifecycle {
    ignore_changes = [ami] # don't replace the node every time AL2023 publishes a new AMI
  }
}

resource "aws_eip_association" "k3s" {
  instance_id   = aws_instance.k3s.id
  allocation_id = aws_eip.k3s.id
}

# ---------------- cost guardrail ----------------
resource "aws_budgets_budget" "monthly" {
  name         = "k3s-lab-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email]
  }
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}
