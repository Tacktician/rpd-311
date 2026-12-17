terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.70" }
    tls = { source = "hashicorp/tls", version = "~> 4.0" }
  }
  backend "local" {} # path set by up.sh via -backend-config; see the README to move to S3
  # Local state by default, kept under ~/.passport-kit/<name> by up.sh. For a team, switch to an S3
  # backend (see the README) so the state is shared and a teardown can run from any machine.
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = var.name
      ManagedBy = "passport-kit"
      Scenario  = "eks-dedicated"
    }
  }
}
