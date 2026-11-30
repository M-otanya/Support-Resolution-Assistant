terraform {
 required_version = ">= 1.6"
 required_providers {
  aws = { source = "hashicorp/aws", version = "~> 6.0" }
  archive = { source = "hashicorp/archive", version = "~> 2.4" }
 }
}
provider "aws" {
 region = var.region
}
data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
