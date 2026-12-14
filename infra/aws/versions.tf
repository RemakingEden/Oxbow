terraform {
  required_version = ">= 1.11.0, < 2.0.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  backend "s3" {}
}

provider "aws" {
  region = var.aws_region
  endpoints {
    cloudwatchlogs = "https://logs.${var.aws_region}.api.aws"
  }
  default_tags {
    tags = {
      Application = "Oxbow"
      Project     = var.project_slug
      ManagedBy   = "Terraform"
    }
  }
}
