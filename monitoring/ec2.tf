# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# One private arm64 host runs the whole stack with docker compose (stack/).
# The instance is disposable: config comes from S3 (config.tf), secrets from
# Secrets Manager, and all state lives on the separate data volume.

data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

data "aws_subnet" "monitoring" {
  id = var.subnet_id
}

resource "aws_instance" "monitoring" {
  count = var.create_host ? 1 : 0

  ami                         = data.aws_ssm_parameter.al2023_arm64.value
  instance_type               = var.instance_type
  subnet_id                   = var.subnet_id
  associate_public_ip_address = false
  vpc_security_group_ids      = [aws_security_group.monitoring[0].id]
  iam_instance_profile        = aws_iam_instance_profile.monitoring.name
  monitoring                  = false

  # Fixed cost: never bill surplus CPU credits. Ec2CpuCreditsLow warns first.
  credit_specification {
    cpu_credits = "standard"
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
    # 2 hops: YACE, Prometheus (ec2_sd) and Alertmanager (SNS) run in
    # containers and take the instance role from IMDS.
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size
    encrypted             = true
    delete_on_termination = true
  }

  lifecycle {
    # Don't replace the host every time AWS publishes a new AL2023 AMI.
    ignore_changes = [ami]
  }

  tags = {
    Name       = var.name
    Monitoring = "node-exporter"
    Team       = "platform"
  }
}

resource "aws_ebs_volume" "data" {
  count = var.create_host ? 1 : 0

  availability_zone = data.aws_subnet.monitoring.availability_zone
  size              = var.data_volume_size
  type              = "gp3"
  encrypted         = true

  tags = { Name = "${var.name}-data" }
}

resource "aws_volume_attachment" "data" {
  count = var.create_host ? 1 : 0

  device_name = "/dev/sdf"
  volume_id   = aws_ebs_volume.data[0].id
  instance_id = aws_instance.monitoring[0].id
}

# --- Who watches the watcher -----------------------------------------------------
# These alarms run in CloudWatch, outside the host, and go to the same
# monitoring-critical topic as critical alerts.

resource "aws_cloudwatch_metric_alarm" "system_check" {
  count = var.create_host ? 1 : 0

  alarm_name          = "${var.name}-host-system-check-failed"
  alarm_description   = "AWS hardware/network problem under the monitoring host. EC2 recovers it onto new hardware (same ID, IP and volumes)."
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  dimensions          = { InstanceId = aws_instance.monitoring[0].id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  alarm_actions = [
    "arn:${data.aws_partition.current.partition}:automate:${var.region}:ec2:recover",
    aws_sns_topic.critical.arn,
  ]
  ok_actions = [aws_sns_topic.critical.arn]
}

resource "aws_cloudwatch_metric_alarm" "instance_check" {
  count = var.create_host ? 1 : 0

  alarm_name          = "${var.name}-host-instance-check-failed"
  alarm_description   = "The monitoring host OS is unresponsive. EC2 reboots it."
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_Instance"
  dimensions          = { InstanceId = aws_instance.monitoring[0].id }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  alarm_actions = [
    "arn:${data.aws_partition.current.partition}:automate:${var.region}:ec2:reboot",
    aws_sns_topic.critical.arn,
  ]
  ok_actions = [aws_sns_topic.critical.arn]
}

# Dead man's switch: stack/heartbeat.sh (every 2 min) publishes 1 only when
# Prometheus is healthy AND the always-firing Watchdog alert is active in
# Alertmanager, i.e. the whole rule -> alert path works. Missing = breaching.
locals {
  heartbeat_namespace = "Monitoring/Stack"
}

resource "aws_cloudwatch_metric_alarm" "heartbeat" {
  count = var.create_host ? 1 : 0

  alarm_name          = "${var.name}-heartbeat-missing"
  alarm_description   = "Prometheus or Alertmanager on the monitoring host is down or not evaluating rules for 15 minutes. See monitoring/RUNBOOKS.md#watchdog."
  namespace           = local.heartbeat_namespace
  metric_name         = "Heartbeat"
  dimensions          = { Host = var.name }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.critical.arn]
  ok_actions          = [aws_sns_topic.critical.arn]
}
