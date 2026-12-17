# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

variable "region" {
  description = "AWS region of the monitoring host and of everything it watches."
  type        = string
  default     = "us-east-1"
}

variable "account_id" {
  description = "AWS account allowed for this configuration."
  type        = string
  default     = "960410382237"
}

variable "name" {
  description = "Name prefix for all resources."
  type        = string
  default     = "monitoring"
}

variable "vpc_id" {
  description = "VPC of the monitoring host (default VPC, shared with calc and otel-demo)."
  type        = string
  default     = "vpc-043897a2ddd934611"
}

variable "subnet_id" {
  description = "Private subnet of the monitoring host (otel-demo-private-us-east-1a, routed through the otel-demo NAT gateway). No public IP."
  type        = string
  default     = "subnet-04acd3dab19bf0591"
}

variable "instance_type" {
  description = "Monitoring host type. t4g.small (2 vCPU, 2 GiB, arm64) fits ~50k active series."
  type        = string
  default     = "t4g.small"
}

variable "root_volume_size" {
  description = "Root volume (GiB): OS and container images."
  type        = number
  default     = 16
}

variable "data_volume_size" {
  description = "Data volume (GiB) mounted at /data: Prometheus TSDB (15d / 15GB retention), Alertmanager and Grafana state."
  type        = number
  default     = 20
}

variable "alert_email" {
  description = "Email subscribed to the monitoring-critical SNS topic (critical alerts and the monitoring host's own alarms). Empty = none."
  type        = string
  default     = "zack@naviteq.io"
}

variable "ecs_cluster_name" {
  description = "ECS cluster whose task stop events become CloudWatch metrics (Monitoring/ECS)."
  type        = string
  default     = "otel-demo"
}

variable "scrape_ingress" {
  description = <<-EOT
    Security groups (by name, in var.vpc_id) that must accept scrapes from the
    monitoring host, with the TCP port range. Add an entry when you add a new
    EC2 instance or service to monitoring (see README.md).
  EOT
  type = map(object({
    from_port   = number
    to_port     = number
    description = string
  }))
  default = {
    "calc-web" = {
      from_port   = 9100
      to_port     = 9100
      description = "Prometheus (monitoring) -> node_exporter"
    }
    "calc-k3s" = {
      from_port   = 9100
      to_port     = 9100
      description = "Prometheus (monitoring) -> node_exporter"
    }
    "otel-demo-tasks" = {
      from_port   = 8888
      to_port     = 8889
      description = "Prometheus (monitoring) -> otel-collector metrics"
    }
  }
}

variable "create_host" {
  description = <<-EOT
    Create the monitoring host and what needs it (security group, data volume,
    host alarms, SSM associations). false keeps only the config bucket, IAM,
    secrets, SNS and event plumbing. The first rollout applies false, then true,
    because one OpsAgent session policy can't hold the permissions for both.
  EOT
  type        = bool
  default     = false
}
