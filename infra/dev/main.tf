# The dev site, https://obeditordev.oballiance.org. GitHub Actions applies this
# (.github/workflows/dev.yaml); people only plan.

terraform {
  required_version = "~> 1.17.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }

  # The bucket is given at init, as its name holds the AWS account's number:
  #   terraform init -backend-config="bucket=…"
  backend "s3" {
    key          = "ob-editor/dev.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = {
      Project     = "ob-editor"
      Environment = "dev"
    }
  }
}

module "site" {
  source   = "../modules/site"
  name     = "ob-editor-dev"
  hostname = "obeditordev.oballiance.org"

  # Remove this line once the certificate is issued
  use_hostname = false

  # The OAuth app "Orange Button Editor (dev)". The workflow builds the editor with the same ID.
  github_client_id = "Ov23liHELnw21XE4wysg"
  secret_parameter = "/ob-editor/dev/github-client-secret"
  auth_bundle      = "${path.root}/../../dist-auth/index.mjs"
}

output "bucket" {
  description = "Where the bundle is uploaded"
  value       = module.site.bucket
}

output "url" {
  description = "Where people open the site"
  value       = module.site.url
}

output "distribution_domain" {
  description = "What the obeditordev CNAME points at"
  value       = module.site.distribution_domain
}
