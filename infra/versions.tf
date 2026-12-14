# Declare Terraform and provider compatibility requirements.
terraform {
  required_version = ">= 1.6"
  # AWS provisions cloud resources; archive packages Python source.
  required_providers {
    aws     = { source = "hashicorp/aws", version = "~> 6.0" }
    archive = { source = "hashicorp/archive", version = "~> 2.4" }
  }
}
# Use the selected region and credentials available to Terraform.
provider "aws" {
  region = var.region
}
# Read the AWS account ID for resource policies.
data "aws_caller_identity" "current" {}
# Read the AWS partition for ARN construction.
data "aws_partition" "current" {}
