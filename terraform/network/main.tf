locals {
  name = "${var.project_name}-${var.environment}-origin"
}

data "aws_caller_identity" "current" {}

data "aws_instance" "origin" {
  instance_id = var.origin_instance_id
}

# ---------------------------------------------------------------------------
# Provider side (AAPB VPC): internal NLB -> origin, published as an endpoint
# service. PrivateLink works with overlapping CIDRs and is one-directional:
# CLAMS can reach the origin, the origin cannot reach CLAMS.
# ---------------------------------------------------------------------------

resource "aws_subnet" "nlb" {
  for_each = var.nlb_subnets

  vpc_id                  = var.aapb_vpc_id
  availability_zone       = each.key
  cidr_block              = each.value
  map_public_ip_on_launch = false

  tags = { Name = "${local.name}-nlb-${each.key}" }
}

# No routes beyond the VPC-local one, so nothing in these subnets reaches the
# internet.
resource "aws_route_table" "nlb" {
  vpc_id = var.aapb_vpc_id

  tags = { Name = "${local.name}-nlb" }
}

resource "aws_route_table_association" "nlb" {
  for_each = aws_subnet.nlb

  subnet_id      = each.value.id
  route_table_id = aws_route_table.nlb.id
}

resource "aws_lb" "origin" {
  name               = local.name
  load_balancer_type = "network"
  internal           = true
  subnets            = [for s in aws_subnet.nlb : s.id]

  # The origin is in one AZ, but the endpoint may land in another.
  enable_cross_zone_load_balancing = true
}

resource "aws_lb_target_group" "origin" {
  name        = local.name
  port        = 443
  protocol    = "TCP"
  vpc_id      = var.aapb_vpc_id
  target_type = "instance"

  # PrivateLink traffic always arrives from the NLB's private IPs. Disabling
  # preservation makes every source look the same to the origin SG.
  preserve_client_ip = "false"

  health_check {
    protocol = "TCP"
    port     = "traffic-port"
  }
}

resource "aws_lb_target_group_attachment" "origin" {
  target_group_arn = aws_lb_target_group.origin.arn
  target_id        = var.origin_instance_id
  port             = 443
}

# TLS passes through untouched, so the origin's own certificate is still what
# Traefik validates.
resource "aws_lb_listener" "origin" {
  load_balancer_arn = aws_lb.origin.arn
  port              = 443
  protocol          = "TCP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.origin.arn
  }
}

resource "aws_vpc_endpoint_service" "origin" {
  acceptance_required        = true
  network_load_balancer_arns = [aws_lb.origin.arn]
  allowed_principals         = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"]

  tags = { Name = local.name }
}

# Dedicated SG for the origin. Do not edit the VPC's default SG: it is shared
# with aapb-demo, the stopped old prod instance and the FixIt+ RDS instance.
# Attach this one to the origin during the lockdown (see PRIVATE-NETWORK.md).
resource "aws_security_group" "origin" {
  name        = "${local.name}-instance"
  description = "AAPB origin: 443 from the PrivateLink NLB only"
  vpc_id      = var.aapb_vpc_id

  tags = { Name = "${local.name}-instance" }
}

resource "aws_vpc_security_group_ingress_rule" "https_from_nlb" {
  for_each = aws_subnet.nlb

  security_group_id = aws_security_group.origin.id
  description       = "HTTPS from the PrivateLink NLB (${each.key})"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value.cidr_block
}

resource "aws_vpc_security_group_ingress_rule" "extra" {
  for_each = { for i, r in var.extra_origin_ingress : tostring(i) => r }

  security_group_id = aws_security_group.origin.id
  description       = each.value.description
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.origin.id
  description       = "Outbound (ACME, SES, S3, GitHub, package repos)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# ---------------------------------------------------------------------------
# Consumer side (CLAMS VPC): interface endpoint + private DNS for the origin
# name, so Traefik's ExternalName Service and the human-id forwardAuth keep
# using aapb-prod.wgbh-mla.org unchanged.
# ---------------------------------------------------------------------------

resource "aws_security_group" "endpoint" {
  name        = "${local.name}-endpoint"
  description = "CLAMS clients of the AAPB origin PrivateLink endpoint"
  vpc_id      = var.clams_vpc_id

  tags = { Name = "${local.name}-endpoint" }
}

resource "aws_vpc_security_group_ingress_rule" "endpoint_https" {
  for_each = toset(var.clams_client_cidrs)

  security_group_id = aws_security_group.endpoint.id
  description       = "HTTPS from CLAMS"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value
}

resource "aws_vpc_endpoint" "origin" {
  vpc_id             = var.clams_vpc_id
  service_name       = aws_vpc_endpoint_service.origin.service_name
  vpc_endpoint_type  = "Interface"
  subnet_ids         = var.clams_endpoint_subnet_ids
  security_group_ids = [aws_security_group.endpoint.id]

  tags = { Name = local.name }
}

# The endpoint's own auto_accept left the connection pending, so accept it
# explicitly. Any other endpoint to this service stays pending until accepted.
resource "aws_vpc_endpoint_connection_accepter" "origin" {
  vpc_endpoint_service_id = aws_vpc_endpoint_service.origin.id
  vpc_endpoint_id         = aws_vpc_endpoint.origin.id
}

# A private hosted zone is authoritative for its whole name inside the VPC: a
# name with no record returns NXDOMAIN rather than falling back to the public
# zone. The zone therefore always has a record. It starts with the current
# public IP (no change on apply), and use_private_link flips it to the endpoint.
resource "aws_route53_zone" "origin" {
  name    = var.origin_domain
  comment = "Private view of the AAPB origin for the CLAMS VPC"

  vpc {
    vpc_id = var.clams_vpc_id
  }
}

resource "aws_route53_record" "origin" {
  zone_id = aws_route53_zone.origin.zone_id
  name    = var.origin_domain
  type    = "A"
  ttl     = var.use_private_link ? null : 60
  records = var.use_private_link ? null : [var.public_origin_ip]

  # Never point DNS at an endpoint that has not been accepted.
  depends_on = [aws_vpc_endpoint_connection_accepter.origin]

  dynamic "alias" {
    for_each = var.use_private_link ? { endpoint = aws_vpc_endpoint.origin.dns_entry[0] } : {}

    content {
      name                   = alias.value.dns_name
      zone_id                = alias.value.hosted_zone_id
      evaluate_target_health = false
    }
  }
}

# ---------------------------------------------------------------------------
# Admin access without inbound SSH: SSM Session Manager and Run Command.
# The role is created here. Attaching it to the instance is a one-off CLI call
# (see the output), because the instance itself is not managed by this module.
# ---------------------------------------------------------------------------

resource "aws_iam_role" "ssm" {
  name = "${local.name}-ssm"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.ssm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ssm" {
  name = "${local.name}-ssm"
  role = aws_iam_role.ssm.name
}

# ---------------------------------------------------------------------------
# Observation: who actually talks to the origin today. There are no VPC flow
# logs, so without this the direct callers can only be found in Apache logs.
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "flow" {
  count = var.enable_flow_logs ? 1 : 0

  name              = "/aapb/${var.environment}/origin-flow-logs"
  retention_in_days = var.flow_log_retention_days
}

resource "aws_iam_role" "flow" {
  count = var.enable_flow_logs ? 1 : 0

  name = "${local.name}-flow-logs"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "flow" {
  count = var.enable_flow_logs ? 1 : 0

  name = "write-flow-logs"
  role = aws_iam_role.flow[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogStream",
        "logs:PutLogEvents",
        "logs:DescribeLogStreams",
      ]
      Resource = "${aws_cloudwatch_log_group.flow[0].arn}:*"
    }]
  })
}

resource "aws_flow_log" "origin" {
  count = var.enable_flow_logs ? 1 : 0

  eni_id               = data.aws_instance.origin.network_interface_id
  traffic_type         = "ALL"
  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.flow[0].arn
  iam_role_arn         = aws_iam_role.flow[0].arn
}
