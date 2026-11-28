# AWS footprint for the pipeline — all within free tier:
#   * ECR repo: immutable tags, scan-on-push, encryption, lifecycle cleanup (stay under 500MB)
#   * GitHub OIDC provider + role: CI gets short-lived creds, NO access keys stored in GitHub
#   * Role trust is pinned to ONE repo and ONE branch (main) — forks / PRs cannot push images

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  # For a team setup, move state to S3 with native locking:
  # backend "s3" { bucket = "<state-bucket>" key = "devsecops/terraform.tfstate" region = "us-east-1" use_lockfile = true encrypt = true }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Project   = "secure-payments-devsecops"
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

# ---------------- ECR ----------------
resource "aws_ecr_repository" "api" {
  name                 = var.ecr_repo_name
  image_tag_mutability = "IMMUTABLE" # a tag can never be silently repointed
  force_delete         = true        # lab convenience so `terraform destroy` is clean

  image_scanning_configuration {
    scan_on_push = true # basic scanning is free; complements Trivy in CI
  }

  encryption_configuration {
    encryption_type = "AES256" # KMS CMK costs $1/mo; AES256 is free and encrypted at rest
  }
}

resource "aws_ecr_lifecycle_policy" "api" {
  repository = aws_ecr_repository.api.name
  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged (incl. orphaned signature/SBOM) after 3 days"
        selection    = { tagStatus = "untagged", countType = "sinceImagePushed", countUnit = "days", countNumber = 3 }
        action       = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep only the last 15 images to stay within the 500MB free tier"
        selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 15 }
        action       = { type = "expire" }
      }
    ]
  })
}

# ---------------- GitHub OIDC ----------------
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # AWS no longer validates thumbprints for GitHub's OIDC (trusted CA), but the field is still accepted.
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1", "1c58a3a8518e8759bf075b76b750d4f2df264fcd"]
}

locals {
  oidc_provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : "arn:aws:iam::${data.aws_caller_identity.current.account_id}:oidc-provider/token.actions.githubusercontent.com"
}

data "aws_iam_policy_document" "gha_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Only workflows on main of this exact repo, running in the "production" environment
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_owner}/${var.github_repo}:environment:production"]
    }
  }
}

resource "aws_iam_role" "gha_ecr_push" {
  name                 = "gha-${var.github_repo}-ecr-push"
  assume_role_policy   = data.aws_iam_policy_document.gha_trust.json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "ecr_push" {
  statement {
    sid       = "AuthToken"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # this API does not support resource-level permissions
  }
  statement {
    sid = "PushPullThisRepoOnly"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:DescribeImages",
      "ecr:DescribeImageScanFindings",
    ]
    resources = [aws_ecr_repository.api.arn]
  }
}

resource "aws_iam_role_policy" "gha_ecr_push" {
  name   = "ecr-push"
  role   = aws_iam_role.gha_ecr_push.id
  policy = data.aws_iam_policy_document.ecr_push.json
}
