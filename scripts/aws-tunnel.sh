#!/usr/bin/env bash
# Open SSM port-forwarding tunnels to the k3s node (no inbound ports are open on it):
#   127.0.0.1:16443 → node:6443  (Kubernetes API; k3s cert already covers 127.0.0.1)
#   127.0.0.1:8443  → node:443   (Traefik → payments-api)
# Needs the AWS Session Manager plugin. Ctrl+C (or `kill %1 %2`) closes the tunnels.
set -euo pipefail
cd "$(dirname "$0")/../infra/aws-k3s"
command -v session-manager-plugin >/dev/null || { echo "install the Session Manager plugin first (see README)"; exit 1; }
region=$(terraform output -raw aws_region); id=$(terraform output -raw instance_id)
# SSM ends idle sessions after 20 min (account default), so each tunnel reconnects automatically.
fwd() {
  while true; do
    aws ssm start-session --region "$region" --target "$id" --document-name AWS-StartPortForwardingSession \
      --parameters "{\"portNumber\":[\"$1\"],\"localPortNumber\":[\"$2\"]}" >/dev/null 2>&1 || true
    echo "$(date +%H:%M:%S) tunnel :$2 closed, reconnecting..." >&2
    sleep 2
  done &
}
fwd 6443 16443; fwd 443 8443
trap 'kill $(jobs -p) 2>/dev/null' EXIT INT TERM
echo "tunnels up: k8s API https://127.0.0.1:16443 | app https://127.0.0.1:8443  (Ctrl+C to close)"
wait
