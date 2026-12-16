#!/bin/bash
# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# Fires one synthetic alert per severity through the real Alertmanager on the
# monitoring host, to prove routing and delivery end to end. Run on the host:
#   sudo bash /opt/monitoring/stack/test-alerts.sh [minutes-to-live, default 10]
# Expect: critical -> Slack critical channel + SNS email at once;
#         warning  -> Slack warning channel (only SUN-THU 08:00-18:00 Israel,
#                     otherwise held until working hours);
#         info     -> Slack info channel after the 10 min digest wait.
set -euo pipefail
TTL_MIN="${1:-10}"
END=$(date -u -d "+${TTL_MIN} minutes" +%Y-%m-%dT%H:%M:%SZ)
for sev in critical warning info; do
  docker exec alertmanager amtool --alertmanager.url=http://localhost:9093 alert add \
    "MonitoringTestAlert" "severity=${sev}" team=platform env=monitoring test=true \
    --end="$END" \
    --annotation=summary="Test ${sev} alert from the monitoring host (safe to ignore)" \
    --annotation=description="Fired by test-alerts.sh to verify ${sev} routing. Resolves at ${END}." \
    --annotation=runbook_url="https://github.com/zacknaviteq/opentelemetry-demo/blob/main/monitoring/RUNBOOKS.md#monitoringtestalert"
  echo "fired severity=${sev} until ${END}"
done
docker exec alertmanager amtool --alertmanager.url=http://localhost:9093 alert query alertname=MonitoringTestAlert
