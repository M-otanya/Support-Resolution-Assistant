output "slack_command_url" {
 value = "${aws_apigatewayv2_api.slack.api_endpoint}/slack/commands"
}
output "documents_bucket" {
 value = aws_s3_bucket.docs.id
}
output "state_table" {
 value = aws_dynamodb_table.state.name
}
output "secret_names" {
 value = {for k,v in aws_secretsmanager_secret.integration:k=>v.name}
}
