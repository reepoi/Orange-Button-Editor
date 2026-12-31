# The editor's static site: a private bucket that only its CloudFront distribution can read.

terraform {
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
}

variable "name" {
  description = "Prefix of every resource's name, e.g. ob-editor-dev"
  type        = string
}

variable "hostname" {
  description = "The site's address, e.g. obeditordev.oballiance.org"
  type        = string
}

variable "use_hostname" {
  description = "Whether the site answers at its hostname, which needs the issued certificate, or only at CloudFront's own address"
  type        = bool
  default     = true
}

data "aws_caller_identity" "current" {}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

# Made by infra/bootstrap, and issued once its validation record is in the domain's DNS, at Wix
data "aws_acm_certificate" "site" {
  count       = var.use_hostname ? 1 : 0
  domain      = var.hostname
  statuses    = ["ISSUED"]
  most_recent = true
}

resource "aws_s3_bucket" "site" {
  bucket = "${var.name}-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_public_access_block" "site" {
  bucket                  = aws_s3_bucket.site.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "site" {
  statement {
    sid       = "ThisDistributionReads"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.site.arn}/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.site.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "site" {
  bucket     = aws_s3_bucket.site.id
  policy     = data.aws_iam_policy_document.site.json
  depends_on = [aws_s3_bucket_public_access_block.site]
}

resource "aws_cloudfront_origin_access_control" "site" {
  name                              = var.name
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "pages" {
  name    = "${var.name}-pages"
  runtime = "cloudfront-js-2.0"
  comment = "Serves index.html for the app's routes"
  code    = file("${path.module}/pages.js")
  publish = true
}

resource "aws_cloudfront_response_headers_policy" "site" {
  name = var.name

  security_headers_config {
    # csp.txt is also what `vite preview` sends, so the browser tests run under it
    content_security_policy {
      content_security_policy = trimspace(file("${path.module}/csp.txt"))
      override                = true
    }
    strict_transport_security {
      access_control_max_age_sec = 31536000
      override                   = true
    }
    content_type_options {
      override = true
    }
    referrer_policy {
      referrer_policy = "strict-origin-when-cross-origin"
      override        = true
    }
  }
}

resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  comment             = var.name
  aliases             = var.use_hostname ? [var.hostname] : []
  default_root_object = "index.html"
  is_ipv6_enabled     = true
  http_version        = "http2and3"
  price_class         = "PriceClass_100"

  origin {
    origin_id                = "site"
    domain_name              = aws_s3_bucket.site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
  }

  origin {
    origin_id                = "auth"
    domain_name              = split("/", aws_lambda_function_url.auth.function_url)[2]
    origin_access_control_id = aws_cloudfront_origin_access_control.auth.id
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }

  # /auth/callback, where GitHub sends the popup back to, is a page of the app's, not one of these
  dynamic "ordered_cache_behavior" {
    for_each = ["/auth/token", "/auth/refresh", "/auth/signout"]
    content {
      path_pattern               = ordered_cache_behavior.value
      target_origin_id           = "auth"
      allowed_methods            = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
      cached_methods             = ["GET", "HEAD"]
      viewer_protocol_policy     = "https-only"
      cache_policy_id            = data.aws_cloudfront_cache_policy.disabled.id
      origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.all_but_host.id
      response_headers_policy_id = aws_cloudfront_response_headers_policy.site.id
    }
  }

  # Hashed files. A missing one stays an error.
  ordered_cache_behavior {
    path_pattern               = "/assets/*"
    target_origin_id           = "site"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    viewer_protocol_policy     = "redirect-to-https"
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.site.id
  }

  default_cache_behavior {
    target_origin_id           = "site"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    viewer_protocol_policy     = "redirect-to-https"
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.site.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.pages.arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = !var.use_hostname
    acm_certificate_arn            = one(data.aws_acm_certificate.site[*].arn)
    ssl_support_method             = var.use_hostname ? "sni-only" : null
    minimum_protocol_version       = var.use_hostname ? "TLSv1.2_2021" : null
  }
}

output "bucket" {
  description = "Where the bundle is uploaded"
  value       = aws_s3_bucket.site.id
}

output "url" {
  description = "Where people open the site"
  value       = "https://${var.use_hostname ? var.hostname : aws_cloudfront_distribution.site.domain_name}"
}

output "distribution_domain" {
  description = "What the hostname's CNAME points at"
  value       = aws_cloudfront_distribution.site.domain_name
}
