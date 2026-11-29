terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Project   = "secure-payments-devsecops"
      Cluster   = "k3s-aws"
      ManagedBy = "terraform"
    }
  }
}
