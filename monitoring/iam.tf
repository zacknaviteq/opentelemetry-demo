# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# Instance role of the monitoring host: SSM agent, read-only discovery and
# CloudWatch reads for Prometheus/YACE, its own config bucket and secrets,
# publish to the critical topic, and its heartbeat metric. Nothing else.

data "aws_iam_policy_document" "assume_ec2" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "monitoring" {
  name               = "${var.name}-prometheus"
  description        = "Monitoring host (Prometheus, Alertmanager, Grafana, YACE)"
  assume_role_policy = data.aws_iam_policy_document.assume_ec2.json
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.monitoring.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "monitoring" {
  statement {
    sid = "Ec2ServiceDiscovery"
    actions = [
      "ec2:DescribeInstances",
      "ec2:DescribeAvailabilityZones",
    ]
    resources = ["*"]
  }

  statement {
    sid = "CloudWatchExporterRead"
    actions = [
      "cloudwatch:GetMetricData",
      "cloudwatch:GetMetricStatistics",
      "cloudwatch:ListMetrics",
      "tag:GetResources",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "HeartbeatMetric"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = [local.heartbeat_namespace]
    }
  }

  statement {
    sid       = "ConfigBucketList"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.config.arn]
  }

  statement {
    sid       = "ConfigBucketRead"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.config.arn}/*"]
  }

  statement {
    sid     = "ReadSecrets"
    actions = ["secretsmanager:GetSecretValue"]
    resources = [
      aws_secretsmanager_secret.slack.arn,
      aws_secretsmanager_secret.grafana_admin.arn,
    ]
  }

  statement {
    sid       = "StoreGeneratedGrafanaPassword"
    actions   = ["secretsmanager:PutSecretValue"]
    resources = [aws_secretsmanager_secret.grafana_admin.arn]
  }

  statement {
    sid       = "PublishCriticalAlerts"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.critical.arn]
  }
}

resource "aws_iam_role_policy" "monitoring" {
  name   = "${var.name}-prometheus"
  role   = aws_iam_role.monitoring.id
  policy = data.aws_iam_policy_document.monitoring.json
}

resource "aws_iam_instance_profile" "monitoring" {
  name = "${var.name}-prometheus"
  role = aws_iam_role.monitoring.name
}
