# Copy into Slack slash-command configuration.
output "slack_command_url" {
  value = "${aws_apigatewayv2_api.slack.api_endpoint}/slack/commands"
}
# Use this bucket to upload approved documents.
output "documents_bucket" {
  value = aws_s3_bucket.docs.id
}
# Register Slack user roles and inspect document revision state here.
output "state_table" {
  value = aws_dynamodb_table.state.name
}
# Find these secrets in the AWS console to replace placeholders.
output "secret_names" {
  value = { for k, v in aws_secretsmanager_secret.integration : k => v.name }
}
