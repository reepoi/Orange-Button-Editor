# Applied by hand, by an AWS administrator, before GitHub Actions can deploy anything: the bucket
# that holds the other configs' state, GitHub's sign-in to AWS, and each environment's
# certificate and roles. Its own state is local (see infra/README.md).

terraform {
  required_version = "~> 1.17.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

variable "create_github_provider" {
  description = "false when the AWS account already has GitHub's OIDC provider, as it can have only one"
  type        = bool
  default     = true
}

provider "aws" {
  region = "us-east-1"

  default_tags {
    tags = { Project = "ob-editor" }
  }
}

data "aws_caller_identity" "current" {}

resource "aws_s3_bucket" "state" {
  bucket = "oballiance-terraform-state-${data.aws_caller_identity.current.account_id}"

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "state" {
  statement {
    sid       = "OnlyTLS"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.state.arn, "${aws_s3_bucket.state.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket     = aws_s3_bucket.state.id
  policy     = data.aws_iam_policy_document.state.json
  depends_on = [aws_s3_bucket_public_access_block.state]
}

resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_github_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_github_provider ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

module "dev" {
  source            = "../modules/access"
  name              = "ob-editor-dev"
  environment       = "dev"
  hostname          = "obeditordev.oballiance.org"
  repository        = "reepoi/Orange-Button-Editor"
  repository_id     = "492883377"
  branch            = "elm-rewrite"
  oidc_provider_arn = one(concat(aws_iam_openid_connect_provider.github[*].arn, data.aws_iam_openid_connect_provider.github[*].arn))
  state_bucket_arn  = aws_s3_bucket.state.arn
  state_key         = "ob-editor/dev.tfstate"
}

output "certificate_record" {
  description = "To add at Wix"
  value       = module.dev.certificate_record
}

output "github_variables" {
  description = "To set as variables of the GitHub repository"
  value = {
    TF_STATE_BUCKET     = aws_s3_bucket.state.id
    DEV_PLAN_ROLE_ARN   = module.dev.plan_role_arn
    DEV_DEPLOY_ROLE_ARN = module.dev.deploy_role_arn
  }
}
