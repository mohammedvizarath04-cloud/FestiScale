terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
    archive = { source = "hashicorp/archive", version = "~> 2.4" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = { Project = "FestiScale", Environment = "hackathon" }
  }
}

locals {
  prefix = "${var.project_name}-${random_id.suffix.hex}"
  api_name = "${local.prefix}-api"
  worker_name = "${local.prefix}-worker"
  website_origin = "http://${aws_s3_bucket_website_configuration.web.website_endpoint}"
}

resource "random_id" "suffix" { byte_length = 4 }
resource "random_password" "admin" {
  length = 32
  special = false
}

# Static website. Production: private bucket + CloudFront OAC + HTTPS.
resource "aws_s3_bucket" "web" {
  bucket = "${local.prefix}-web"
  force_destroy = true
}
resource "aws_s3_bucket_ownership_controls" "web" {
  bucket = aws_s3_bucket.web.id
  rule { object_ownership = "BucketOwnerEnforced" }
}
resource "aws_s3_bucket_server_side_encryption_configuration" "web" {
  bucket = aws_s3_bucket.web.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}
resource "aws_s3_bucket_website_configuration" "web" {
  bucket = aws_s3_bucket.web.id
  index_document { suffix = "index.html" }
}
resource "aws_s3_bucket_public_access_block" "web" {
  bucket = aws_s3_bucket.web.id
  block_public_acls = true
  ignore_public_acls = true
  block_public_policy = !var.public_website
  restrict_public_buckets = !var.public_website
}
resource "aws_s3_bucket_policy" "web" {
  count = var.public_website ? 1 : 0
  bucket = aws_s3_bucket.web.id
  policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = "*", Action = "s3:GetObject", Resource = "${aws_s3_bucket.web.arn}/*" }] })
  depends_on = [aws_s3_bucket_public_access_block.web, aws_s3_bucket_ownership_controls.web]
}
resource "aws_s3_object" "index" {
  bucket = aws_s3_bucket.web.id
  key = "index.html"
  content = replace(file("${path.module}/../frontend/index.html"), "__FESTISCALE_API_URL__", aws_apigatewayv2_api.http.api_endpoint)
  content_type = "text/html; charset=utf-8"
  etag = md5(replace(file("${path.module}/../frontend/index.html"), "__FESTISCALE_API_URL__", aws_apigatewayv2_api.http.api_endpoint))
}
resource "aws_s3_object" "assets" {
  for_each = { "style.css" = "text/css", "app.js" = "application/javascript" }
  bucket = aws_s3_bucket.web.id
  key = each.key
  source = "${path.module}/../frontend/${each.key}"
  content_type = each.value
  etag = filemd5("${path.module}/../frontend/${each.key}")
}

# Durable queue, dead-letter queue, and on-demand database.
resource "aws_sqs_queue" "dlq" {
  name = "${local.prefix}-dlq"
  message_retention_seconds = 345600
  sqs_managed_sse_enabled = true
}
resource "aws_sqs_queue" "orders" {
  name = "${local.prefix}-orders"
  visibility_timeout_seconds = 180
  message_retention_seconds = 86400
  receive_wait_time_seconds = 20
  sqs_managed_sse_enabled = true
  redrive_policy = jsonencode({ deadLetterTargetArn = aws_sqs_queue.dlq.arn, maxReceiveCount = 5 })
}
resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id
  redrive_allow_policy = jsonencode({ redrivePermission = "byQueue", sourceQueueArns = [aws_sqs_queue.orders.arn] })
}
resource "aws_dynamodb_table" "bookings" {
  name = "${local.prefix}-bookings"
  billing_mode = "PAY_PER_REQUEST"
  hash_key = "booking_id"
  attribute {
    name = "booking_id"
    type = "S"
  }
  # DynamoDB encrypts at rest by default using its AWS-owned key.
}

# Narrow execution permissions; no EC2 or VPC required for managed services.
resource "aws_iam_role" "api" {
  name = local.api_name
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }] })
}
resource "aws_iam_role" "worker" {
  name = local.worker_name
  assume_role_policy = aws_iam_role.api.assume_role_policy
}
resource "aws_cloudwatch_log_group" "lambda" {
  for_each = { api = local.api_name, worker = local.worker_name }
  name = "/aws/lambda/${each.value}"
  retention_in_days = 3
}
resource "aws_iam_role_policy" "api" {
  name = "api-access"
  role = aws_iam_role.api.id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.lambda["api"].arn}:*" },
    { Effect = "Allow", Action = ["sqs:SendMessage", "sqs:GetQueueAttributes"], Resource = aws_sqs_queue.orders.arn },
    { Effect = "Allow", Action = ["dynamodb:Scan"], Resource = aws_dynamodb_table.bookings.arn },
    { Effect = "Allow", Action = ["cloudwatch:GetMetricStatistics"], Resource = "*" }
  ] })
}
resource "aws_iam_role_policy" "worker" {
  name = "worker-access"
  role = aws_iam_role.worker.id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.lambda["worker"].arn}:*" },
    { Effect = "Allow", Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"], Resource = aws_sqs_queue.orders.arn },
    { Effect = "Allow", Action = ["dynamodb:PutItem"], Resource = aws_dynamodb_table.bookings.arn }
  ] })
}

data "archive_file" "api" {
  type = "zip"
  source_file = "${path.module}/../backend/book_ticket.py"
  output_path = "${path.module}/book_ticket.zip"
}
data "archive_file" "worker" {
  type = "zip"
  source_file = "${path.module}/../backend/process_order.py"
  output_path = "${path.module}/process_order.zip"
}
resource "aws_lambda_function" "api" {
  function_name = local.api_name
  role = aws_iam_role.api.arn
  runtime = "python3.12"
  handler = "book_ticket.lambda_handler"
  filename = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256
  memory_size = 128
  timeout = 15
  environment {
    variables = {
      QUEUE_URL = aws_sqs_queue.orders.url
      TABLE_NAME = aws_dynamodb_table.bookings.name
      ADMIN_TOKEN = random_password.admin.result
      API_ID = aws_apigatewayv2_api.http.id
      WORKER_NAME = local.worker_name
    }
  }
  depends_on = [aws_iam_role_policy.api]
}
resource "aws_lambda_function" "worker" {
  function_name = local.worker_name
  role = aws_iam_role.worker.arn
  runtime = "python3.12"
  handler = "process_order.lambda_handler"
  filename = data.archive_file.worker.output_path
  source_code_hash = data.archive_file.worker.output_base64sha256
  memory_size = 128
  timeout = 30
  environment { variables = { TABLE_NAME = aws_dynamodb_table.bookings.name } }
  depends_on = [aws_iam_role_policy.worker]
}
resource "aws_lambda_event_source_mapping" "orders" {
  event_source_arn = aws_sqs_queue.orders.arn
  function_name = aws_lambda_function.worker.arn
  batch_size = 10
  function_response_types = ["ReportBatchItemFailures"]
  scaling_config { maximum_concurrency = 5 }
  depends_on = [aws_iam_role_policy.worker]
}

resource "aws_apigatewayv2_api" "http" {
  name = local.api_name
  protocol_type = "HTTP"
  cors_configuration {
    allow_origins = [local.website_origin, "http://localhost:8000", "http://127.0.0.1:8000"]
    allow_methods = ["GET", "POST", "OPTIONS"]
    allow_headers = ["content-type", "x-admin-token"]
    max_age = 300
  }
}
resource "aws_apigatewayv2_integration" "api" {
  api_id = aws_apigatewayv2_api.http.id
  integration_type = "AWS_PROXY"
  integration_uri = aws_lambda_function.api.invoke_arn
  integration_method = "POST"
  payload_format_version = "2.0"
}
resource "aws_apigatewayv2_route" "api" {
  for_each = toset(["POST /book", "GET /metrics", "GET /bookings"])
  api_id = aws_apigatewayv2_api.http.id
  route_key = each.key
  target = "integrations/${aws_apigatewayv2_integration.api.id}"
}
resource "aws_lambda_permission" "gateway" {
  statement_id = "AllowHttpApi"
  action = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal = "apigateway.amazonaws.com"
  source_arn = "${aws_apigatewayv2_api.http.execution_arn}/*/*/*"
}
resource "aws_cloudwatch_log_group" "gateway" {
  name = "/aws/apigateway/${local.api_name}"
  retention_in_days = 3
}
resource "aws_apigatewayv2_stage" "default" {
  api_id = aws_apigatewayv2_api.http.id
  name = "$default"
  auto_deploy = true
  default_route_settings {
    throttling_burst_limit = 30
    throttling_rate_limit = 20
  }
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.gateway.arn
    format = jsonencode({ requestId = "$context.requestId", route = "$context.routeKey", status = "$context.status", responseLatency = "$context.responseLatency" })
  }
}

resource "aws_cloudwatch_metric_alarm" "backlog" {
  alarm_name = "${local.prefix}-queue-backlog"
  namespace = "AWS/SQS"
  metric_name = "ApproximateNumberOfMessagesVisible"
  dimensions = { QueueName = aws_sqs_queue.orders.name }
  statistic = "Maximum"
  period = 60
  evaluation_periods = 1
  threshold = 50
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data = "notBreaching"
}
resource "aws_cloudwatch_metric_alarm" "dlq" {
  alarm_name = "${local.prefix}-dead-letter"
  namespace = "AWS/SQS"
  metric_name = "ApproximateNumberOfMessagesVisible"
  dimensions = { QueueName = aws_sqs_queue.dlq.name }
  statistic = "Maximum"
  period = 60
  evaluation_periods = 1
  threshold = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data = "notBreaching"
}
resource "aws_cloudwatch_metric_alarm" "api_errors" {
  alarm_name = "${local.prefix}-api-errors"
  namespace = "AWS/Lambda"
  metric_name = "Errors"
  dimensions = { FunctionName = aws_lambda_function.api.function_name }
  statistic = "Sum"
  period = 60
  evaluation_periods = 1
  threshold = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data = "notBreaching"
}
# Optional account-wide budget alert, not a hard spending limit.
resource "aws_budgets_budget" "demo" {
  count = var.budget_email == "" ? 0 : 1
  name = "${local.prefix}-budget"
  budget_type = "COST"
  limit_amount = "1.0"
  limit_unit = "USD"
  time_unit = "MONTHLY"
  notification {
    comparison_operator = "GREATER_THAN"
    threshold = 50
    threshold_type = "PERCENTAGE"
    notification_type = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }
}
