#!/bin/bash
# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# Dead man's switch, run every 2 minutes by monitoring-heartbeat.timer
# (installed by sync.sh). Publishes Monitoring/Stack Heartbeat=1 only when
# Prometheus is healthy and the always-firing Watchdog alert is active in
# Alertmanager (rules evaluate and alerts arrive). Otherwise 0. The CloudWatch
# alarm monitoring-heartbeat-missing (monitoring/ec2.tf) pages when it stays
# below 1 or goes missing for 15 minutes.
#   heartbeat.sh <region> <namespace> <host>
set -uo pipefail
REGION="$1"; NAMESPACE="$2"; HOST="$3"

value=1
curl -fsS --max-time 5 localhost:9090/-/healthy >/dev/null || value=0
curl -fsS --max-time 5 'localhost:9093/api/v2/alerts?active=true&filter=alertname%3D%22Watchdog%22' \
  | grep -q '"alertname":"Watchdog"' || value=0

aws cloudwatch put-metric-data --region "$REGION" --namespace "$NAMESPACE" \
  --metric-name Heartbeat --dimensions "Host=${HOST}" --unit Count --value "$value"
echo "heartbeat=${value}"
