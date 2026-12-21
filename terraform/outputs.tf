output "website_url" {
  description = "Public HTTP demo URL, or local hosting instructions if public_website is false."
  value = var.public_website ? local.website_origin : "http://localhost:8000 (start local server; pass api query parameter)"
}
output "api_url" { value = aws_apigatewayv2_api.http.api_endpoint }
output "admin_token" {
  value = random_password.admin.result
  sensitive = true
}
output "queue_url" { value = aws_sqs_queue.orders.url }
output "table_name" { value = aws_dynamodb_table.bookings.name }
output "api_function" { value = aws_lambda_function.api.function_name }
output "worker_function" { value = aws_lambda_function.worker.function_name }
