output "public_ip" {
  value = aws_eip.k3s.public_ip
}

output "instance_id" {
  value = aws_instance.k3s.id
}

output "app_url" {
  value = "https://${aws_eip.k3s.public_ip}/healthz (self-signed cert: use curl -k)"
}

output "next_steps" {
  value = "Bootstrap takes ~5 min. Then: ../../scripts/aws-kubeconfig.sh && KUBECONFIG=~/.kube/k3s-aws.yaml kubectl get pods -A"
}

output "aws_region" {
  value = var.aws_region
}
