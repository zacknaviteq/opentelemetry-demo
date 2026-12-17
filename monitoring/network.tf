# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# The monitoring host accepts no inbound traffic at all: the UIs are reached
# through SSM port forwarding only. It scrapes other hosts over private IPs.

resource "aws_security_group" "monitoring" {
  count = var.create_host ? 1 : 0

  name        = var.name
  description = "Prometheus/Grafana host. No inbound; use SSM port forwarding."
  vpc_id      = var.vpc_id

  tags = { Name = var.name }
}

resource "aws_vpc_security_group_egress_rule" "all" {
  count = var.create_host ? 1 : 0

  security_group_id = aws_security_group.monitoring[0].id
  description       = "Scrapes in the VPC; AWS APIs, images and packages via NAT"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# Scrape targets: one ingress rule per target security group, source = the
# monitoring security group (never a CIDR, never public).
data "aws_security_group" "scrape_target" {
  for_each = var.scrape_ingress

  name   = each.key
  vpc_id = var.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "scrape" {
  for_each = var.create_host ? var.scrape_ingress : {}

  security_group_id            = data.aws_security_group.scrape_target[each.key].id
  description                  = each.value.description
  referenced_security_group_id = aws_security_group.monitoring[0].id
  ip_protocol                  = "tcp"
  from_port                    = each.value.from_port
  to_port                      = each.value.to_port

  tags = { Name = "${var.name}-scrape" }
}
