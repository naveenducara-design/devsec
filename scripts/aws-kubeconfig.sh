#!/usr/bin/env bash
# Fetch the k3s admin kubeconfig over SSM Run Command (no SSH, no open port 22) and point
# it at the node's Elastic IP. Writes ~/.kube/k3s-aws.yaml (mode 600).
#   ./scripts/aws-kubeconfig.sh && export KUBECONFIG=~/.kube/k3s-aws.yaml
set -euo pipefail
cd "$(dirname "$0")/../infra/aws-k3s"
region=$(terraform output -raw aws_region 2>/dev/null || echo ap-southeast-2)
id=$(terraform output -raw instance_id); ip=$(terraform output -raw public_ip)
cmd=$(aws ssm send-command --region "$region" --instance-ids "$id" --document-name AWS-RunShellScript \
      --parameters 'commands=["cat /etc/rancher/k3s/k3s.yaml"]' --query Command.CommandId --output text)
for _ in $(seq 1 30); do
  st=$(aws ssm get-command-invocation --region "$region" --command-id "$cmd" --instance-id "$id" --query Status --output text 2>/dev/null || true)
  [[ $st == Success ]] && break
  [[ $st == Failed || $st == Cancelled || $st == TimedOut ]] && { echo "SSM command $st"; exit 1; }
  sleep 2
done
umask 077; mkdir -p ~/.kube
aws ssm get-command-invocation --region "$region" --command-id "$cmd" --instance-id "$id" \
  --query StandardOutputContent --output text \
  | sed "s#https://127.0.0.1:6443#https://$ip:6443#; s#: default\$#: k3s-aws#" > ~/.kube/k3s-aws.yaml
echo "wrote ~/.kube/k3s-aws.yaml → export KUBECONFIG=~/.kube/k3s-aws.yaml"
