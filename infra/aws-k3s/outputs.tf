output "public_ip" {
  value = aws_eip.k3s.public_ip
}

output "instance_id" {
  value = aws_instance.k3s.id
}

output "app_url" {
  value = "No public ingress. Run ../../scripts/aws-tunnel.sh, then: curl -k https://127.0.0.1:8443/healthz"
}

output "next_steps" {
  value = "Bootstrap ~5 min. Then: ../../scripts/aws-kubeconfig.sh && ../../scripts/aws-tunnel.sh && KUBECONFIG=~/.kube/k3s-aws.yaml kubectl get pods -A"
}

output "aws_region" {
  value = var.aws_region
}
