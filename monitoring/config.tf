# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# Config delivery: Terraform uploads stack/ to a private bucket, and the SSM
# association "monitoring-sync" runs stack/sync.sh on the host. The content
# hash is part of the association, so every config change re-runs it
# (pull images, compose up, hot reload). It also runs daily to self-heal.

locals {
  stack_dir = "${path.module}/stack"
  # Unit tests stay in Git; the host does not need them.
  stack_files = toset([
    for f in fileset(local.stack_dir, "**") : f if !startswith(f, "prometheus/tests/")
  ])
  config_hash = sha256(join(",", [
    for f in sort(tolist(local.stack_files)) : "${f}=${filesha256("${local.stack_dir}/${f}")}"
  ]))
  content_types = {
    json = "application/json"
    yml  = "text/yaml"
    sh   = "text/x-shellscript"
    tmpl = "text/plain"
  }
}

resource "aws_s3_bucket" "config" {
  bucket = "${var.name}-config-${var.account_id}"
  # Holds only a copy of stack/ from Git.
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "config" {
  bucket                  = aws_s3_bucket.config.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "config" {
  bucket = aws_s3_bucket.config.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "config" {
  bucket = aws_s3_bucket.config.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "config" {
  bucket = aws_s3_bucket.config.id
  rule {
    id     = "expire-old-versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

data "aws_iam_policy_document" "config_bucket" {
  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.config.arn, "${aws_s3_bucket.config.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "config" {
  bucket = aws_s3_bucket.config.id
  policy = data.aws_iam_policy_document.config_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.config]
}

resource "aws_s3_object" "stack" {
  for_each = local.stack_files

  bucket       = aws_s3_bucket.config.id
  key          = "stack/${each.value}"
  source       = "${local.stack_dir}/${each.value}"
  source_hash  = filemd5("${local.stack_dir}/${each.value}")
  content_type = lookup(local.content_types, reverse(split(".", each.value))[0], "text/plain")

  depends_on = [aws_s3_bucket_server_side_encryption_configuration.config]
}

resource "aws_ssm_association" "sync" {
  count = var.create_host ? 1 : 0

  association_name    = "${var.name}-sync"
  name                = "AWS-RunShellScript"
  schedule_expression = "rate(1 day)"

  targets {
    key    = "InstanceIds"
    values = [aws_instance.monitoring[0].id]
  }

  parameters = {
    executionTimeout = "1800"
    commands = join("\n", [
      "# monitoring config ${local.config_hash}",
      "set -eu",
      "aws s3 cp --only-show-errors --region ${var.region} s3://${aws_s3_bucket.config.id}/stack/sync.sh /usr/local/sbin/monitoring-sync.sh",
      "chmod 0700 /usr/local/sbin/monitoring-sync.sh",
      join(" ", [
        "/usr/local/sbin/monitoring-sync.sh",
        aws_s3_bucket.config.id,
        var.region,
        aws_ebs_volume.data[0].id,
        aws_secretsmanager_secret.slack.name,
        aws_secretsmanager_secret.grafana_admin.name,
        local.heartbeat_namespace,
        var.name,
      ]),
    ])
  }

  depends_on = [
    aws_s3_object.stack,
    aws_volume_attachment.data,
    aws_iam_role_policy.monitoring,
    aws_iam_role_policy_attachment.ssm_core,
  ]
}

# --- node_exporter on every EC2 instance tagged Monitoring=node-exporter ----------
# Tag an instance (and allow 9100 from the monitoring SG, var.scrape_ingress):
# State Manager installs node_exporter and Prometheus discovers it (ec2_sd).

resource "aws_ssm_document" "node_exporter" {
  count = var.create_host ? 1 : 0

  name            = "${var.name}-install-node-exporter"
  document_type   = "Command"
  document_format = "JSON"

  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Install or upgrade Prometheus node_exporter (systemd, :9100). Source: monitoring/stack/node-exporter/install.sh"
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "installNodeExporter"
      precondition = {
        StringEquals = ["platformType", "Linux"]
      }
      inputs = {
        timeoutSeconds = "600"
        runCommand     = split("\n", trimspace(file("${local.stack_dir}/node-exporter/install.sh")))
      }
    }]
  })
}

resource "aws_ssm_association" "node_exporter" {
  count = var.create_host ? 1 : 0

  association_name    = "${var.name}-node-exporter"
  name                = aws_ssm_document.node_exporter[0].name
  document_version    = aws_ssm_document.node_exporter[0].latest_version
  schedule_expression = "rate(1 day)"
  max_concurrency     = "50%"
  max_errors          = "100%"

  targets {
    key    = "tag:Monitoring"
    values = ["node-exporter"]
  }
}
