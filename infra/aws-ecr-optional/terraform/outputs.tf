output "ecr_repository_url" {
  value = aws_ecr_repository.api.repository_url
}

output "ecr_registry" {
  value = split("/", aws_ecr_repository.api.repository_url)[0]
}

output "gha_role_arn" {
  description = "Put this in the GitHub repo variable AWS_ROLE_ARN"
  value       = aws_iam_role.gha_ecr_push.arn
}
