locals {
 functions = toset(["ingress","answer","indexer","jira"])
 queues = toset(["answer","indexer"])
 secret_templates = {
  slack = { signing_secret = "REPLACE_ME", bot_token = "REPLACE_ME" }
  jira = { base_url = "REPLACE_ME", email = "REPLACE_ME", api_token = "REPLACE_ME" }
 }
}
resource "aws_secretsmanager_secret" "integration" {
 for_each = local.secret_templates
 name = "${var.name}/${each.key}"
}
resource "aws_secretsmanager_secret_version" "placeholder" {
 for_each = local.secret_templates
 secret_id = aws_secretsmanager_secret.integration[each.key].id
 secret_string = jsonencode(each.value)
 lifecycle {
  ignore_changes = [secret_string]
 }
}
resource "aws_s3_bucket" "docs" {
 bucket_prefix = "${var.name}-"
}
resource "aws_s3_bucket_public_access_block" "docs" {
 bucket = aws_s3_bucket.docs.id
 block_public_acls = true
 block_public_policy = true
 ignore_public_acls = true
 restrict_public_buckets = true
}
resource "aws_s3_bucket_versioning" "docs" {
 bucket = aws_s3_bucket.docs.id
 versioning_configuration {
  status = "Enabled"
 }
}
resource "aws_dynamodb_table" "state" {
 name = "${var.name}-state"
 billing_mode = "PAY_PER_REQUEST"
 hash_key = "pk"
 attribute {
  name = "pk"
  type = "S"
 }
}
resource "aws_sqs_queue" "dead" {
 for_each = local.queues
 name = "${var.name}-${each.key}-dlq"
 message_retention_seconds = 1209600
}
resource "aws_sqs_queue" "work" {
 for_each = local.queues
 name = "${var.name}-${each.key}"
 visibility_timeout_seconds = 900
 redrive_policy = jsonencode({deadLetterTargetArn=aws_sqs_queue.dead[each.key].arn,maxReceiveCount=4})
}
resource "aws_sqs_queue_policy" "s3" {
 queue_url = aws_sqs_queue.work["indexer"].url
 policy = jsonencode({Version="2012-10-17",Statement=[{Effect="Allow",Principal={Service="s3.amazonaws.com"},Action="sqs:SendMessage",Resource=aws_sqs_queue.work["indexer"].arn,Condition={ArnEquals={"aws:SourceArn"=aws_s3_bucket.docs.arn},StringEquals={"aws:SourceAccount"=data.aws_caller_identity.current.account_id}}}]})
}
resource "aws_s3_bucket_notification" "docs" {
 bucket = aws_s3_bucket.docs.id
 queue {
  queue_arn = aws_sqs_queue.work["indexer"].arn
  events = ["s3:ObjectCreated:*","s3:ObjectRemoved:*"]
 }
 depends_on = [aws_sqs_queue_policy.s3]
}
resource "aws_iam_role" "lambda" {
 for_each = local.functions
 name = "${var.name}-${each.key}"
 assume_role_policy = jsonencode({Version="2012-10-17",Statement=[{Effect="Allow",Principal={Service="lambda.amazonaws.com"},Action="sts:AssumeRole"}]})
}
resource "aws_iam_role_policy_attachment" "logs" {
 for_each = local.functions
 role = aws_iam_role.lambda[each.key].name
 policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}
resource "aws_opensearchserverless_security_policy" "encryption" {
 name = var.name
 type = "encryption"
 policy = jsonencode({Rules=[{ResourceType="collection",Resource=["collection/${var.name}"]}],AWSOwnedKey=true})
}
resource "aws_opensearchserverless_security_policy" "network" {
 name = var.name
 type = "network"
 policy = jsonencode([{Rules=[{ResourceType="collection",Resource=["collection/${var.name}"]}],AllowFromPublic=true}])
}
resource "aws_opensearchserverless_collection" "vectors" {
 name = var.name
 type = "VECTORSEARCH"
 standby_replicas = "DISABLED"
 depends_on = [aws_opensearchserverless_security_policy.encryption,aws_opensearchserverless_security_policy.network]
}
resource "aws_opensearchserverless_access_policy" "data" {
 name = var.name
 type = "data"
 policy = jsonencode([{Rules=[{ResourceType="index",Resource=["index/${var.name}/passages"],Permission=["aoss:CreateIndex","aoss:DescribeIndex","aoss:ReadDocument","aoss:WriteDocument"]}],Principal=[aws_iam_role.lambda["indexer"].arn,aws_iam_role.lambda["answer"].arn]}])
}
locals {
 bedrock_arns = ["arn:${data.aws_partition.current.partition}:bedrock:${var.region}::foundation-model/amazon.titan-embed-text-v2:0","arn:${data.aws_partition.current.partition}:bedrock:${var.region}::foundation-model/${var.model_id}"]
 statements = {
 ingress = [
  {Effect="Allow",Action=["secretsmanager:GetSecretValue"],Resource=[aws_secretsmanager_secret.integration["slack"].arn]},
  {Effect="Allow",Action=["sqs:SendMessage"],Resource=[aws_sqs_queue.work["answer"].arn]}
 ]
 answer = [
  {Effect="Allow",Action=["sqs:ReceiveMessage","sqs:DeleteMessage","sqs:GetQueueAttributes"],Resource=[aws_sqs_queue.work["answer"].arn]},
  {Effect="Allow",Action=["dynamodb:GetItem"],Resource=[aws_dynamodb_table.state.arn]},
  {Effect="Allow",Action=["secretsmanager:GetSecretValue"],Resource=[aws_secretsmanager_secret.integration["slack"].arn]},
  {Effect="Allow",Action=["bedrock:InvokeModel"],Resource=local.bedrock_arns},
  {Effect="Allow",Action=["aoss:APIAccessAll"],Resource=[aws_opensearchserverless_collection.vectors.arn]}
 ]
 indexer = [
  {Effect="Allow",Action=["sqs:ReceiveMessage","sqs:DeleteMessage","sqs:GetQueueAttributes"],Resource=[aws_sqs_queue.work["indexer"].arn]},
  {Effect="Allow",Action=["s3:GetObject","s3:GetObjectVersion"],Resource=["${aws_s3_bucket.docs.arn}/*"]},
  {Effect="Allow",Action=["dynamodb:GetItem","dynamodb:PutItem"],Resource=[aws_dynamodb_table.state.arn]},
  {Effect="Allow",Action=["bedrock:InvokeModel"],Resource=local.bedrock_arns},
  {Effect="Allow",Action=["aoss:APIAccessAll"],Resource=[aws_opensearchserverless_collection.vectors.arn]}
 ]
 jira = [
  {Effect="Allow",Action=["secretsmanager:GetSecretValue"],Resource=[aws_secretsmanager_secret.integration["jira"].arn]},
  {Effect="Allow",Action=["s3:PutObject"],Resource=["${aws_s3_bucket.docs.arn}/jira/*"]}
 ]
 }
}
resource "aws_iam_role_policy" "runtime" {
 for_each = local.functions
 role = aws_iam_role.lambda[each.key].id
 policy = jsonencode({Version="2012-10-17",Statement=local.statements[each.key]})
}
data "archive_file" "app" {
 type = "zip"
 source_dir = "${path.module}/../app"
 output_path = "${path.module}/app.zip"
}
resource "aws_cloudwatch_log_group" "lambda" {
 for_each = local.functions
 name = "/aws/lambda/${var.name}-${each.key}"
 retention_in_days = 14
}
resource "aws_lambda_function" "app" {
 for_each = local.functions
 function_name = "${var.name}-${each.key}"
 role = aws_iam_role.lambda[each.key].arn
 runtime = "python3.12"
 handler = "handler.${each.key}"
 filename = data.archive_file.app.output_path
 source_code_hash = data.archive_file.app.output_base64sha256
 timeout = each.key == "ingress" ? 5 : 120
 memory_size = 512
 environment {
  variables = {
   TABLE = aws_dynamodb_table.state.name
   BUCKET = aws_s3_bucket.docs.id
   SEARCH = aws_opensearchserverless_collection.vectors.collection_endpoint
   ANSWER_QUEUE = aws_sqs_queue.work["answer"].url
   SLACK_SECRET = aws_secretsmanager_secret.integration["slack"].arn
   JIRA_SECRET = aws_secretsmanager_secret.integration["jira"].arn
   WORKSPACE = var.workspace_id
   MODEL = var.model_id
   JIRA_PROJECT = var.jira_project
  }
 }
 depends_on = [aws_iam_role_policy.runtime,aws_iam_role_policy_attachment.logs,aws_cloudwatch_log_group.lambda,aws_opensearchserverless_access_policy.data]
}
resource "aws_lambda_event_source_mapping" "queue" {
 for_each = local.queues
 event_source_arn = aws_sqs_queue.work[each.key].arn
 function_name = aws_lambda_function.app[each.key].arn
 batch_size = 1
}
resource "aws_apigatewayv2_api" "slack" {
 name = var.name
 protocol_type = "HTTP"
}
resource "aws_apigatewayv2_integration" "slack" {
 api_id = aws_apigatewayv2_api.slack.id
 integration_type = "AWS_PROXY"
 integration_uri = aws_lambda_function.app["ingress"].invoke_arn
 payload_format_version = "2.0"
}
resource "aws_apigatewayv2_route" "slack" {
 api_id = aws_apigatewayv2_api.slack.id
 route_key = "POST /slack/commands"
 target = "integrations/${aws_apigatewayv2_integration.slack.id}"
}
resource "aws_apigatewayv2_stage" "default" {
 api_id = aws_apigatewayv2_api.slack.id
 name = "$default"
 auto_deploy = true
 default_route_settings {
  throttling_burst_limit = 20
  throttling_rate_limit = 10
 }
}
resource "aws_lambda_permission" "api" {
 statement_id = "AllowGateway"
 action = "lambda:InvokeFunction"
 function_name = aws_lambda_function.app["ingress"].function_name
 principal = "apigateway.amazonaws.com"
 source_arn = "${aws_apigatewayv2_api.slack.execution_arn}/*/POST/slack/commands"
}
resource "aws_iam_role" "scheduler" {
 name = "${var.name}-scheduler"
 assume_role_policy = jsonencode({Version="2012-10-17",Statement=[{Effect="Allow",Principal={Service="scheduler.amazonaws.com"},Action="sts:AssumeRole"}]})
}
resource "aws_iam_role_policy" "scheduler" {
 role = aws_iam_role.scheduler.id
 policy = jsonencode({Version="2012-10-17",Statement=[{Effect="Allow",Action="lambda:InvokeFunction",Resource=aws_lambda_function.app["jira"].arn}]})
}
resource "aws_scheduler_schedule" "jira" {
 name = "${var.name}-jira"
 schedule_expression = "rate(1 hour)"
 state = "DISABLED"
 flexible_time_window {
  mode = "OFF"
 }
 target {
  arn = aws_lambda_function.app["jira"].arn
  role_arn = aws_iam_role.scheduler.arn
 }
 depends_on = [aws_iam_role_policy.scheduler]
}
