terraform {
  required_version = ">= 1.6"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Recommended: keep state in S3 instead of on your laptop.
  # Create the bucket once (manually), then uncomment and run `terraform init -migrate-state`.
  # backend "s3" {
  #   bucket       = "expense-tracker-tfstate-<your-name>"
  #   key          = "expense-tracker/terraform.tfstate"
  #   region       = "eu-central-1"
  #   use_lockfile = true
  #   encrypt      = true
  # }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project   = var.project_name
      ManagedBy = "terraform"
    }
  }
}
