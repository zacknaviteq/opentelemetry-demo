# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

output "instance_id" {
  description = "Monitoring host."
  value       = one(aws_instance.monitoring[*].id)
}

output "private_ip" {
  description = "Private IP of the monitoring host (no public IP)."
  value       = one(aws_instance.monitoring[*].private_ip)
}

output "grafana_tunnel" {
  description = "Open Grafana on http://localhost:3000 (user admin, password in Secrets Manager monitoring/grafana-admin)."
  value       = var.create_host ? "aws ssm start-session --region ${var.region} --target ${aws_instance.monitoring[0].id} --document-name AWS-StartPortForwardingSession --parameters portNumber=3000,localPortNumber=3000" : null
}

output "prometheus_tunnel" {
  description = "Open Prometheus on http://localhost:9090."
  value       = var.create_host ? "aws ssm start-session --region ${var.region} --target ${aws_instance.monitoring[0].id} --document-name AWS-StartPortForwardingSession --parameters portNumber=9090,localPortNumber=9090" : null
}

output "alertmanager_tunnel" {
  description = "Open Alertmanager on http://localhost:9093."
  value       = var.create_host ? "aws ssm start-session --region ${var.region} --target ${aws_instance.monitoring[0].id} --document-name AWS-StartPortForwardingSession --parameters portNumber=9093,localPortNumber=9093" : null
}

output "config_bucket" {
  description = "Bucket with the copy of stack/ the host syncs from."
  value       = aws_s3_bucket.config.id
}

output "config_hash" {
  description = "Hash of stack/ deployed to the host (also in the monitoring-sync association)."
  value       = local.config_hash
}

output "critical_topic_arn" {
  description = "SNS topic for critical alerts."
  value       = aws_sns_topic.critical.arn
}

output "slack_secret_console_url" {
  description = "Where to paste the Slack webhooks."
  value       = "https://${var.region}.console.aws.amazon.com/secretsmanager/secret?name=${aws_secretsmanager_secret.slack.name}&region=${var.region}"
}
