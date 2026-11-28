variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "github_owner" {
  type        = string
  description = "GitHub user/org that owns the repo"
}

variable "github_repo" {
  type        = string
  description = "GitHub repository name (without owner)"
}

variable "ecr_repo_name" {
  type    = string
  default = "secure-payments-api"
}

variable "create_oidc_provider" {
  type        = bool
  default     = true
  description = "Set false if the account already has the GitHub OIDC provider (only one is allowed per account)"
}
