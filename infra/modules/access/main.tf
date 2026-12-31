# What an environment needs before GitHub Actions can deploy it: its certificate, the two roles
# the workflow signs in as, one to plan and one to apply, and the sign-in function's role.

terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

variable "name" {
  description = "Prefix of every name in the environment, e.g. ob-editor-dev"
  type        = string
}

variable "environment" {
  description = "The GitHub environment that deploys, and the resources' Environment tag"
  type        = string
}

variable "hostname" {
  type = string
}

variable "repository" {
  description = "owner/name of the GitHub repository that deploys"
  type        = string
}

variable "repository_id" {
  description = "Its number, which no other repository gets if it is renamed or deleted"
  type        = string
}

variable "branch" {
  description = "The only branch that deploys"
  type        = string
}

variable "oidc_provider_arn" {
  type = string
}

variable "state_bucket_arn" {
  type = string
}

variable "state_key" {
  type = string
}

variable "secret_parameter" {
  description = "Name of the SSM parameter, made by hand, that holds the GitHub OAuth app's secret"
  type        = string
}

data "aws_caller_identity" "current" {}

locals {
  github      = "token.actions.githubusercontent.com"
  account     = data.aws_caller_identity.current.account_id
  site_bucket = "arn:aws:s3:::${var.name}-${local.account}"
  function    = "arn:aws:cloudfront::${local.account}:function/${var.name}-*"
  auth        = "arn:aws:lambda:us-east-1:${local.account}:function:${var.name}-auth"
}

resource "aws_acm_certificate" "site" {
  domain_name       = var.hostname
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Planning: read-only, for pull requests from the repository's own branches. GitHub gives a pull
# request from a fork no token to sign in with.
data "aws_iam_policy_document" "plan_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github}:sub"
      values   = ["repo:${var.repository}:pull_request"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github}:repository_id"
      values   = [var.repository_id]
    }
  }
}

data "aws_iam_policy_document" "read" {
  statement {
    sid       = "FindState"
    actions   = ["s3:ListBucket"]
    resources = [var.state_bucket_arn]
  }
  statement {
    sid       = "ReadState"
    actions   = ["s3:GetObject"]
    resources = ["${var.state_bucket_arn}/${var.state_key}"]
  }
  statement {
    sid = "ReadSiteBucketSettings"
    actions = [
      "s3:ListBucket",
      "s3:GetBucket*",
      "s3:Get*Configuration",
      "s3:ListTagsForResource",
    ]
    resources = [local.site_bucket]
  }
  statement {
    sid = "ReadCloudFrontAndCertificates"
    actions = [
      "cloudfront:Describe*",
      "cloudfront:Get*",
      "cloudfront:List*",
      "acm:DescribeCertificate",
      "acm:GetCertificate",
      "acm:ListCertificates",
      "acm:ListTagsForCertificate",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "ReadSignInFunction"
    actions   = ["lambda:Get*", "lambda:List*"]
    resources = [local.auth, "${local.auth}:*"]
  }
}

resource "aws_iam_role" "plan" {
  name               = "${var.name}-plan"
  assume_role_policy = data.aws_iam_policy_document.plan_trust.json
}

resource "aws_iam_role_policy" "plan" {
  name   = "read"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.read.json
}

# The sign-in function (infra/modules/site/auth.tf): it can read its secret and write its log,
# nothing else. The deploy role cannot change this role, only give it to that function.
data "aws_iam_policy_document" "auth_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "auth" {
  statement {
    sid       = "ReadSecret"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:aws:ssm:us-east-1:${local.account}:parameter${var.secret_parameter}"]
  }
  statement {
    sid       = "WriteLog"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.auth.arn}:*"]
  }
}

resource "aws_iam_role" "auth" {
  name               = "${var.name}-auth"
  assume_role_policy = data.aws_iam_policy_document.auth_trust.json
}

resource "aws_iam_role_policy" "auth" {
  name   = "sign-in"
  role   = aws_iam_role.auth.id
  policy = data.aws_iam_policy_document.auth.json
}

resource "aws_cloudwatch_log_group" "auth" {
  name              = "/aws/lambda/${var.name}-auth"
  retention_in_days = 30
}

# Deploying: only from the one branch. AWS checks the branch itself, so this holds even if the
# GitHub environment is set up without a branch rule.
data "aws_iam_policy_document" "deploy_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [var.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github}:sub"
      values   = ["repo:${var.repository}:environment:${var.environment}"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github}:repository_id"
      values   = [var.repository_id]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.github}:ref"
      values   = ["refs/heads/${var.branch}"]
    }
  }
}

data "aws_iam_policy_document" "deploy" {
  source_policy_documents = [data.aws_iam_policy_document.read.json]

  statement {
    sid       = "WriteState"
    actions   = ["s3:PutObject"]
    resources = ["${var.state_bucket_arn}/${var.state_key}"]
  }
  statement {
    sid       = "LockState"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${var.state_bucket_arn}/${var.state_key}.tflock"]
  }
  statement {
    sid       = "SiteBucket"
    actions   = ["s3:*"]
    resources = [local.site_bucket, "${local.site_bucket}/*"]
  }

  # Creating a distribution tags it, so TagResource is allowed on one with no Environment tag
  # yet; after that, only a distribution tagged as this environment's can be changed.
  statement {
    sid       = "CreateDistribution"
    actions   = ["cloudfront:CreateDistribution"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Environment"
      values   = [var.environment]
    }
  }
  statement {
    sid       = "TagNewDistribution"
    actions   = ["cloudfront:TagResource"]
    resources = ["arn:aws:cloudfront::${local.account}:distribution/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Environment"
      values   = [var.environment]
    }
    condition {
      test     = "Null"
      variable = "aws:ResourceTag/Environment"
      values   = ["true"]
    }
  }
  statement {
    sid = "ChangeOwnDistribution"
    actions = [
      "cloudfront:UpdateDistribution",
      "cloudfront:DeleteDistribution",
      "cloudfront:TagResource",
      "cloudfront:UntagResource",
    ]
    resources = ["arn:aws:cloudfront::${local.account}:distribution/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Environment"
      values   = [var.environment]
    }
  }
  statement {
    sid = "OwnFunctions"
    actions = [
      "cloudfront:UpdateFunction",
      "cloudfront:PublishFunction",
      "cloudfront:DeleteFunction",
      "cloudfront:TagResource",
      "cloudfront:UntagResource",
    ]
    resources = [local.function]
  }
  statement {
    sid       = "SignInFunction"
    actions   = ["lambda:*"]
    resources = [local.auth, "${local.auth}:*"]
  }
  statement {
    sid       = "SignInFunctionRole"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.auth.arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["lambda.amazonaws.com"]
    }
  }
  # These take no tags and get random ids, so AWS cannot tell one environment's from another's.
  # Before production shares this account, list the two ids here in place of *.
  statement {
    sid = "SharedKinds"
    actions = [
      "cloudfront:CreateFunction",
      "cloudfront:CreateOriginAccessControl",
      "cloudfront:UpdateOriginAccessControl",
      "cloudfront:DeleteOriginAccessControl",
      "cloudfront:CreateResponseHeadersPolicy",
      "cloudfront:UpdateResponseHeadersPolicy",
      "cloudfront:DeleteResponseHeadersPolicy",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role" "deploy" {
  name               = "${var.name}-deploy"
  assume_role_policy = data.aws_iam_policy_document.deploy_trust.json
}

resource "aws_iam_role_policy" "deploy" {
  name   = "deploy"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}

output "certificate_record" {
  description = "The DNS record that proves the hostname is ours, so the certificate is issued and renewed"
  value = one([
    for o in aws_acm_certificate.site.domain_validation_options :
    { type = o.resource_record_type, name = o.resource_record_name, value = o.resource_record_value }
  ])
}
