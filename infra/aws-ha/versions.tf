terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Recommended once you work with others: keep state in S3.
  # backend "s3" {
  #   bucket       = "expense-tracker-tfstate-<unique-suffix>"
  #   key          = "aws-ha/terraform.tfstate"
  #   region       = "eu-north-1"
  #   use_lockfile = true
  #   encrypt      = true
  # }
}

provider "aws" {
  region = var.aws_region

  # Every resource is tagged, so costs can be filtered by project and environment
  # in the AWS Billing and Cost Management console.
  default_tags {
    tags = {
      Project     = var.project_name
      Environment = "production"
      ManagedBy   = "terraform"
    }
  }
}
