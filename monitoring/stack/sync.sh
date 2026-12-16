#!/bin/bash
# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# Converges the monitoring host. Run as root by the SSM association
# "monitoring-sync" (monitoring/config.tf) on create, on every config change
# and daily. Idempotent.
#   sync.sh <bucket> <region> <data-volume-id> <slack-secret-id> <grafana-secret-id> \
#           <heartbeat-namespace> <host-name>
set -euo pipefail

BUCKET="$1"; REGION="$2"; VOLUME_ID="$3"; SLACK_SECRET="$4"; GRAFANA_SECRET="$5"
HEARTBEAT_NS="$6"; HOST_NAME="$7"
ROOT=/opt/monitoring
COMPOSE_VERSION=v5.8.1
COMPOSE_SHA256_AARCH64=e169103deb35aa6633a78eca0a2a0658275d573dd689a33c839c71badfa00cce

log() { echo "[sync] $*"; }

# 1. Docker + compose plugin.
if ! command -v docker >/dev/null; then
  log "installing docker"
  dnf install -y docker
fi
systemctl enable --now docker
PLUGIN=/usr/local/lib/docker/cli-plugins/docker-compose
if ! "$PLUGIN" version 2>/dev/null | grep -q "${COMPOSE_VERSION#v}"; then
  log "installing docker compose ${COMPOSE_VERSION}"
  mkdir -p "$(dirname "$PLUGIN")"
  curl -fsSL -o /tmp/docker-compose "https://github.com/docker/compose/releases/download/${COMPOSE_VERSION}/docker-compose-linux-aarch64"
  echo "${COMPOSE_SHA256_AARCH64}  /tmp/docker-compose" | sha256sum -c -
  install -m 0755 /tmp/docker-compose "$PLUGIN"
fi

# 2. Data volume (survives instance replacement).
DEV="/dev/disk/by-id/nvme-Amazon_Elastic_Block_Store_${VOLUME_ID//-/}"
for _ in $(seq 1 60); do [ -e "$DEV" ] && break; sleep 5; done
[ -e "$DEV" ] || { log "data volume $VOLUME_ID not attached"; exit 1; }
if ! blkid "$DEV" >/dev/null 2>&1; then
  log "formatting $DEV"
  mkfs.xfs -L promdata "$DEV"
fi
mkdir -p /data
grep -q 'LABEL=promdata' /etc/fstab || echo 'LABEL=promdata /data xfs defaults,nofail 0 2' >> /etc/fstab
mountpoint -q /data || mount /data
mkdir -p /data/prometheus /data/alertmanager /data/grafana
chown 65534:65534 /data/prometheus /data/alertmanager
chown 472:0 /data/grafana

# 3. Config from S3 (written by Terraform from monitoring/stack/).
mkdir -p "$ROOT/stack"
aws s3 sync --region "$REGION" --delete --exact-timestamps "s3://${BUCKET}/stack/" "$ROOT/stack/"

# Grafana dashboards are generated from code (stack/grafana/gen_dashboards.py).
rm -rf "$ROOT/dashboards.new"
python3 "$ROOT/stack/grafana/gen_dashboards.py" "$ROOT/dashboards.new" >/dev/null
# Update in place: Grafana bind-mounts this directory.
mkdir -p "$ROOT/dashboards"
rm -f "$ROOT/dashboards"/*.json
cp "$ROOT/dashboards.new"/*.json "$ROOT/dashboards/"
rm -rf "$ROOT/dashboards.new"
chmod -R a+rX "$ROOT/dashboards"

# 4. Secrets from Secrets Manager -> root-owned files, never in S3 or Git.
umask 077
mkdir -p "$ROOT/secrets/alertmanager" "$ROOT/secrets/grafana"
SLACK_JSON=$(aws secretsmanager get-secret-value --region "$REGION" --secret-id "$SLACK_SECRET" \
  --query SecretString --output text 2>/dev/null || echo '{}')
for sev in critical warning info; do
  url=$(printf '%s' "$SLACK_JSON" | python3 -c "import json,sys
try: d=json.load(sys.stdin)
except Exception: d={}
print(d.get('$sev') or d.get('default') or 'https://hooks.slack.com/services/UNSET/UNSET/UNSET')")
  printf '%s' "$url" > "$ROOT/secrets/alertmanager/slack-$sev"
done
chown -R 65534:65534 "$ROOT/secrets/alertmanager"
chmod 0500 "$ROOT/secrets/alertmanager"; chmod 0400 "$ROOT/secrets/alertmanager"/*

GF_PASS=$(aws secretsmanager get-secret-value --region "$REGION" --secret-id "$GRAFANA_SECRET" \
  --query SecretString --output text 2>/dev/null || true)
if [ -z "$GF_PASS" ]; then
  log "generating the Grafana admin password into $GRAFANA_SECRET"
  GF_PASS=$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')
  aws secretsmanager put-secret-value --region "$REGION" --secret-id "$GRAFANA_SECRET" --secret-string "$GF_PASS" >/dev/null
fi
printf '%s' "$GF_PASS" > "$ROOT/secrets/grafana/admin-password"
chown 472:0 "$ROOT/secrets/grafana/admin-password"; chmod 0400 "$ROOT/secrets/grafana/admin-password"
chmod 0755 "$ROOT/secrets/grafana"
unset GF_PASS SLACK_JSON
umask 022

# 5. Start/update containers, then hot-reload configs (compose only recreates
#    a container when its image or definition changed).
cd "$ROOT/stack"
docker compose pull --quiet
docker compose up -d --remove-orphans
for port in 9090 9093; do
  for _ in $(seq 1 30); do curl -fs "localhost:${port}/-/ready" >/dev/null && break; sleep 2; done
  curl -fsS -X POST "localhost:${port}/-/reload"
done
docker image prune -f >/dev/null

# 6. Dead man's switch (CloudWatch alarm monitoring-heartbeat-missing).
install -m 0755 "$ROOT/stack/heartbeat.sh" /usr/local/sbin/monitoring-heartbeat.sh
cat > /etc/systemd/system/monitoring-heartbeat.service <<UNIT_EOF
[Unit]
Description=Monitoring stack heartbeat to CloudWatch
After=docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/monitoring-heartbeat.sh ${REGION} ${HEARTBEAT_NS} ${HOST_NAME}
UNIT_EOF
cat > /etc/systemd/system/monitoring-heartbeat.timer <<'UNIT_EOF'
[Unit]
Description=Monitoring stack heartbeat every 2 minutes

[Timer]
OnBootSec=3min
OnUnitActiveSec=2min
AccuracySec=10s

[Install]
WantedBy=timers.target
UNIT_EOF
systemctl daemon-reload
systemctl enable --now monitoring-heartbeat.timer

docker compose ps
log "done"
