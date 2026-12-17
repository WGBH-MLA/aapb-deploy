terraform {
  # 1.10 added native S3 locking (use_lockfile), so no DynamoDB table is needed.
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  backend "s3" {
    bucket       = "aapb-terraform-state"
    key          = "network/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

# The AAPB VPC and the CLAMS VPC are in the same account and region.
provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = var.tags
  }
}
