# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# ECS has no metric for task failures. EventBridge sends the "Task State
# Change" events of unexpected stops in the otel-demo cluster to a log group,
# and metric filters turn them into Monitoring/ECS metrics that YACE exports
# (alerts EcsTaskCrashLooping, EcsTaskOomKilled, EcsTaskStoppedUnexpectedly).
# Normal stops (the nightly scale-down, deploys) are filtered out, so the
# metrics exist only when something goes wrong: near-zero cost.

locals {
  ecs_cluster_arn       = "arn:${data.aws_partition.current.partition}:ecs:${var.region}:${var.account_id}:cluster/${var.ecs_cluster_name}"
  ecs_metric_ns         = "Monitoring/ECS"
  unexpected_stop_codes = ["EssentialContainerExited", "TaskFailedToStart", "SpotInterruption"]
}

resource "aws_cloudwatch_event_rule" "ecs_task_stopped" {
  name        = "${var.name}-ecs-task-stopped"
  description = "Unexpected task stops in the ${var.ecs_cluster_name} ECS cluster -> metrics for Prometheus"

  event_pattern = jsonencode({
    source      = ["aws.ecs"]
    detail-type = ["ECS Task State Change"]
    detail = {
      clusterArn = [local.ecs_cluster_arn]
      lastStatus = ["STOPPED"]
      stopCode   = local.unexpected_stop_codes
    }
  })
}

resource "aws_cloudwatch_log_group" "ecs_task_stopped" {
  name              = "/aws/events/${var.name}-ecs-task-stopped"
  retention_in_days = 14
}

data "aws_iam_policy_document" "events_to_logs" {
  statement {
    actions = ["logs:CreateLogStream", "logs:PutLogEvents"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com", "delivery.logs.amazonaws.com"]
    }
    resources = ["${aws_cloudwatch_log_group.ecs_task_stopped.arn}:*"]
  }
}

resource "aws_cloudwatch_log_resource_policy" "events_to_logs" {
  policy_name     = "${var.name}-eventbridge-to-logs"
  policy_document = data.aws_iam_policy_document.events_to_logs.json
}

resource "aws_cloudwatch_event_target" "ecs_task_stopped_logs" {
  rule = aws_cloudwatch_event_rule.ecs_task_stopped.name
  arn  = aws_cloudwatch_log_group.ecs_task_stopped.arn

  depends_on = [aws_cloudwatch_log_resource_policy.events_to_logs]
}

resource "aws_cloudwatch_log_metric_filter" "task_stopped" {
  name           = "${var.name}-ecs-task-stopped"
  log_group_name = aws_cloudwatch_log_group.ecs_task_stopped.name
  pattern        = "{ $.detail.lastStatus = \"STOPPED\" }"

  metric_transformation {
    namespace = local.ecs_metric_ns
    name      = "TaskStopped"
    value     = "1"
    unit      = "Count"
    dimensions = {
      Group    = "$.detail.group"
      StopCode = "$.detail.stopCode"
    }
  }
}

resource "aws_cloudwatch_log_metric_filter" "task_oom_killed" {
  name           = "${var.name}-ecs-task-oom-killed"
  log_group_name = aws_cloudwatch_log_group.ecs_task_stopped.name
  pattern        = "{ $.detail.containers[0].reason = \"OutOfMemoryError*\" || $.detail.containers[1].reason = \"OutOfMemoryError*\" || $.detail.containers[2].reason = \"OutOfMemoryError*\" }"

  metric_transformation {
    namespace = local.ecs_metric_ns
    name      = "TaskOomKilled"
    value     = "1"
    unit      = "Count"
    dimensions = {
      Group = "$.detail.group"
    }
  }
}
