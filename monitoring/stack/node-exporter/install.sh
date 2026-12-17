#!/bin/bash
# Copyright The OpenTelemetry Authors
# SPDX-License-Identifier: Apache-2.0

# Installs node_exporter as a systemd service on :9100. Run by the SSM document
# "monitoring-install-node-exporter" on every instance tagged
# Monitoring=node-exporter (monitoring/config.tf). Idempotent; checksum-verified.
set -euo pipefail
VERSION=1.13.1
case "$(uname -m)" in
  x86_64) ARCH=amd64; SHA256=5c00c5234f1ee45900b25539a5a0ab82146a098c15c16a4ec3bc855b597a6477 ;;
  aarch64) ARCH=arm64; SHA256=96d82b3b261803f89815b325601cbbc58f49cd8265617bfde1527211934bdd48 ;;
  *) echo "unsupported arch $(uname -m)"; exit 1 ;;
esac
BIN=/usr/local/bin/node_exporter
if ! "$BIN" --version 2>&1 | grep -q "version ${VERSION} "; then
  TMP=$(mktemp -d)
  NAME="node_exporter-${VERSION}.linux-${ARCH}"
  curl -fsSL -o "$TMP/ne.tgz" "https://github.com/prometheus/node_exporter/releases/download/v${VERSION}/${NAME}.tar.gz"
  echo "${SHA256}  $TMP/ne.tgz" | sha256sum -c -
  tar -xzf "$TMP/ne.tgz" -C "$TMP"
  install -m 0755 "$TMP/${NAME}/node_exporter" "$BIN"
  rm -rf "$TMP"
  CHANGED=1
fi
id node_exporter >/dev/null 2>&1 || useradd --system --no-create-home --shell /sbin/nologin node_exporter
UNIT=/etc/systemd/system/node_exporter.service
NEW_UNIT=$(cat <<'UNIT_EOF'
[Unit]
Description=Prometheus node_exporter
After=network-online.target
Wants=network-online.target

[Service]
User=node_exporter
Group=node_exporter
ExecStart=/usr/local/bin/node_exporter --web.listen-address=:9100 --collector.filesystem.mount-points-exclude=^/(dev|proc|run|sys|var/lib/docker/.+|var/lib/containerd/.+|var/lib/kubelet/.+|var/lib/rancher/.+)($$|/) --no-collector.arp --no-collector.bcache --no-collector.bonding --no-collector.btrfs --no-collector.infiniband --no-collector.ipvs --no-collector.nfs --no-collector.nfsd --no-collector.zfs --no-collector.tapestats --no-collector.fibrechannel
Restart=always
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true

[Install]
WantedBy=multi-user.target
UNIT_EOF
)
if [ "$(cat "$UNIT" 2>/dev/null)" != "$NEW_UNIT" ]; then
  printf '%s\n' "$NEW_UNIT" > "$UNIT"
  CHANGED=1
fi
systemctl daemon-reload
systemctl enable node_exporter
if [ "${CHANGED:-0}" = 1 ]; then systemctl restart node_exporter; else systemctl start node_exporter; fi
# Wait for the endpoint. Read the whole body before grep: `curl | grep -q`
# fails under pipefail (grep exits early, curl gets SIGPIPE, exit 23).
OUT=$(mktemp)
for _ in $(seq 1 15); do
  if curl -fs -o "$OUT" localhost:9100/metrics && grep -q '^node_exporter_build_info' "$OUT"; then
    rm -f "$OUT"
    echo "node_exporter ${VERSION} is up on :9100"
    exit 0
  fi
  sleep 2
done
rm -f "$OUT"
echo "node_exporter did not answer on :9100" >&2
exit 1
