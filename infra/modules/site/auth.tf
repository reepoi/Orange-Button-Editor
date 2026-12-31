# GitHub sign-in: the function in auth/, reached only through the site's own /auth/ paths.
# Its role and log group are infra/modules/access's, so deploying needs no right to make roles.

variable "github_client_id" {
  description = "The GitHub OAuth app's client ID, which is not secret"
  type        = string
}

variable "auth_bundle" {
  description = "The function's built file, from npm run build:auth"
  type        = string
}

variable "secret_parameter" {
  description = "Name of the SSM parameter, made by hand, that holds the OAuth app's secret"
  type        = string
}

data "archive_file" "auth" {
  type        = "zip"
  output_path = "${path.root}/.terraform/auth.zip"

  source {
    content  = file(var.auth_bundle)
    filename = "index.mjs"
  }
}

resource "aws_lambda_function" "auth" {
  function_name    = "${var.name}-auth"
  description      = "Trades GitHub sign-in codes and refresh tokens for access tokens"
  role             = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.name}-auth"
  runtime          = "nodejs24.x"
  architectures    = ["arm64"]
  handler          = "index.handler"
  filename         = data.archive_file.auth.output_path
  source_code_hash = data.archive_file.auth.output_base64sha256
  memory_size      = 256
  timeout          = 15

  # A flood can block sign-in while it lasts, but cannot run up costs
  reserved_concurrent_executions = 5

  environment {
    variables = {
      GITHUB_CLIENT_ID = var.github_client_id
      SECRET_PARAMETER = var.secret_parameter
    }
  }
}

resource "aws_lambda_function_url" "auth" {
  function_name      = aws_lambda_function.auth.function_name
  authorization_type = "AWS_IAM"
}

# Function URLs need both permissions
resource "aws_lambda_permission" "url" {
  statement_id           = "distribution-url"
  function_name          = aws_lambda_function.auth.function_name
  action                 = "lambda:InvokeFunctionUrl"
  principal              = "cloudfront.amazonaws.com"
  source_arn             = aws_cloudfront_distribution.site.arn
  function_url_auth_type = "AWS_IAM"
}

resource "aws_lambda_permission" "invoke" {
  statement_id  = "distribution-invoke"
  function_name = aws_lambda_function.auth.function_name
  action        = "lambda:InvokeFunction"
  principal     = "cloudfront.amazonaws.com"
  source_arn    = aws_cloudfront_distribution.site.arn
}

resource "aws_cloudfront_origin_access_control" "auth" {
  name                              = "${var.name}-auth"
  origin_access_control_origin_type = "lambda"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

# Everything but Host, which has to be the function's own
data "aws_cloudfront_origin_request_policy" "all_but_host" {
  name = "Managed-AllViewerExceptHostHeader"
}
