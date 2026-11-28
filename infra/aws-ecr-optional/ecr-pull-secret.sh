#!/usr/bin/env bash
# kind can't use IAM roles, and ECR tokens expire after 12h. This refreshes the
# `ecr-pull` dockerconfig secret (used by kubelet AND by Kyverno to verify signatures)
# using YOUR local AWS credentials — no long-lived AWS key is ever stored in the cluster.
# Cron it:  0 */6 * * *  /path/to/scripts/ecr-pull-secret.sh >/dev/null 2>&1
set -euo pipefail
region=${AWS_REGION:-$(aws configure get region || echo us-east-1)}
region=${region:-us-east-1}
account=$(aws sts get-caller-identity --query Account --output text)
registry="$account.dkr.ecr.$region.amazonaws.com"
token=$(aws ecr get-login-password --region "$region")
for ns in payments kyverno; do
  kubectl create secret docker-registry ecr-pull -n "$ns" \
    --docker-server="$registry" --docker-username=AWS --docker-password="$token" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "refreshed ecr-pull in $ns ($registry)"
done
