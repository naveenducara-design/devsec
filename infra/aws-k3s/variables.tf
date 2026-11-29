variable "aws_region" {
  type    = string
  default = "ap-southeast-2" # us-east-1 is blocked by this account's AWS-managed SCP
}

variable "instance_type" {
  type        = string
  default     = "c7i-flex.large" # 2 vCPU / 4 GiB; free-plan eligible. k3s + Argo CD + Kyverno need ~3 GiB.
  description = "Check free-plan eligibility: aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true"
}

variable "admin_cidr" {
  type        = string
  description = "Your public IP as x.x.x.x/32. Only this CIDR may reach the k8s API (6443) and the app (80/443)."
  validation {
    condition     = can(cidrhost(var.admin_cidr, 0)) && var.admin_cidr != "0.0.0.0/0"
    error_message = "admin_cidr must be a specific CIDR (e.g. 203.0.113.7/32), never 0.0.0.0/0."
  }
}

variable "k3s_version" {
  type    = string
  default = "v1.34.13+k3s1"
}

variable "argocd_version" {
  type    = string
  default = "v3.6.3"
}

variable "git_repo_url" {
  type    = string
  default = "https://github.com/naveenducara-design/devsec.git"
}

variable "monthly_budget_usd" {
  type    = number
  default = 15
}

variable "alert_email" {
  type        = string
  description = "Where AWS Budgets sends cost alerts (kept out of git via terraform.tfvars)"
}
