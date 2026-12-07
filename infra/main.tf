# Define reusable configuration for the infrastructure.
locals {
 functions = toset(["ingress","answer","indexer","jira"])
 queues = toset(["answer","indexer"])
 secret_templates = {
  slack = { signing_secret = "REPLACE_ME", bot_token = "REPLACE_ME" }
  jira = { base_url = "REPLACE_ME", email = "REPLACE_ME", api_token = "REPLACE_ME" }
 }
}
# Create named secret containers for Slack and Jira credentials.
resource "aws_secretsmanager_secret" "integration" {
 for_each = local.secret_templates
 name = "${var.name}/${each.key}"
}
# Seed placeholders only; enter real credentials in the AWS console.
resource "aws_secretsmanager_secret_version" "placeholder" {
 for_each = local.secret_templates
 secret_id = aws_secretsmanager_secret.integration[each.key].id
 secret_string = jsonencode(each.value)
 lifecycle {
  # Avoid overwriting manually entered values during ordinary updates; replacement can recreate placeholders.
  ignore_changes = [secret_string]
 }
}
# Store source documents and synchronized Jira records before chunking.
resource "aws_s3_bucket" "docs" {
 bucket_prefix = "${var.name}-"
}
# Prevent public access to source documents.
resource "aws_s3_bucket_public_access_block" "docs" {
 bucket = aws_s3_bucket.docs.id
 block_public_acls = true
 block_public_policy = true
 ignore_public_acls = true
 restrict_public_buckets = true
}
# Preserve object revisions so retrieval can distinguish current from obsolete passages.
resource "aws_s3_bucket_versioning" "docs" {
 bucket = aws_s3_bucket.docs.id
 versioning_configuration {
  status = "Enabled"
 }
}
# Store Slack user roles (USER#...) and active document revisions (DOC#...).
resource "aws_dynamodb_table" "state" {
 name = "${var.name}-state"
 billing_mode = "PAY_PER_REQUEST"
 hash_key = "pk"
 attribute {
  name = "pk"
  type = "S"
 }
}
# Retain repeatedly failing messages for investigation.
resource "aws_sqs_queue" "dead" {
 for_each = local.queues
 name = "${var.name}-${each.key}-dlq"
 message_retention_seconds = 1209600
}
# Decouple indexing and answer processing; visibility timeout allows processing and retries.
resource "aws_sqs_queue" "work" {
 for_each = local.queues
 name = "${var.name}-${each.key}"
 visibility_timeout_seconds = 900
 redrive_policy = jsonencode({deadLetterTargetArn=aws_sqs_queue.dead[each.key].arn,maxReceiveCount=4})
}
# Allow the designated S3 bucket and account to publish indexing events.
resource "aws_sqs_queue_policy" "s3" {
 queue_url = aws_sqs_queue.work["indexer"].url
 policy = jsonencode({Version="2012-10-17",Statement=[{Effect="Allow",Principal={Service="s3.amazonaws.com"},Action="sqs:SendMessage",Resource=aws_sqs_queue.work["indexer"].arn,Condition={ArnEquals={"aws:SourceArn"=aws_s3_bucket.docs.arn},StringEquals={"aws:SourceAccount"=data.aws_caller_identity.current.account_id}}}]})
}
# Trigger indexing when source objects are uploaded or removed.
resource "aws_s3_bucket_notification" "docs" {
 bucket = aws_s3_bucket.docs.id
 queue {
  queue_arn = aws_sqs_queue.work["indexer"].arn
  events = ["s3:ObjectCreated:*","s3:ObjectRemoved:*"]
 }
 depends_on = [aws_sqs_queue_policy.s3]
}
# Assign a separate execution identity to each Lambda.
resource "aws_iam_role" "lambda" {
 for_each = local.functions
 name = "${var.name}-${each.key}"
 assume_role_policy = jsonencode({Version="2012-10-17",Statement=[{Effect="Allow",Principal={Service="lambda.amazonaws.com"},Action="sts:AssumeRole"}]})
}
# Grant baseline CloudWatch logging permissions.
resource "aws_iam_role_policy_attachment" "logs" {
 for_each = local.functions
 role = aws_iam_role.lambda[each.key].name
 policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}
# Encrypt collection data at rest with an AWS-owned key.
resource "aws_opensearchserverless_security_policy" "encryption" {
 count = var.enable_opensearch ? 1 : 0
 name = var.name
 type = "encryption"
 policy = jsonencode({Rules=[{ResourceType="collection",Resource=["collection/${var.name}"]}],AWSOwnedKey=true})
}
# Development endpoint is publicly reachable at the network layer but requires authorization.
resource "aws_opensearchserverless_security_policy" "network" {
 count = var.enable_opensearch ? 1 : 0
 name = var.name
 type = "network"
 policy = jsonencode([{Rules=[{ResourceType="collection",Resource=["collection/${var.name}"]}],AllowFromPublic=true}])
}
# Create the vector-search collection without standby replicas for development.
resource "aws_opensearchserverless_collection" "vectors" {
 count = var.enable_opensearch ? 1 : 0
 name = var.name
 type = "VECTORSEARCH"
 standby_replicas = "DISABLED"
 depends_on = [aws_opensearchserverless_security_policy.encryption,aws_opensearchserverless_security_policy.network]
}
# Grant indexing and answer roles data access to the passages index; IAM permissions are also required.
resource "aws_opensearchserverless_access_policy" "data" {
 count = var.enable_opensearch ? 1 : 0
 name = var.name
 type = "data"
 policy = jsonencode([{Rules=[{ResourceType="index",Resource=["index/${var.name}/passages"],Permission=["aoss:CreateIndex","aoss:DescribeIndex","aoss:ReadDocument","aoss:WriteDocument"]}],Principal=[aws_iam_role.lambda["indexer"].arn,aws_iam_role.lambda["answer"].arn]}])
}
# Define reusable configuration for the infrastructure.
locals {
 # Scope model invocation permissions to the embedding and generation models.
 bedrock_arns = ["arn:${data.aws_partition.current.partition}:bedrock:${var.region}::foundation-model/amazon.titan-embed-text-v2:0","arn:${data.aws_partition.current.partition}:bedrock:${var.region}::foundation-model/${var.model_id}"]
 # Define per-function permissions for the services each workflow calls.
 statements = {
 # Ingress verifies Slack credentials and queues questions.
 ingress = [
  {Effect="Allow",Action=["secretsmanager:GetSecretValue"],Resource=[aws_secretsmanager_secret.integration["slack"].arn]},
  {Effect="Allow",Action=["sqs:SendMessage"],Resource=[aws_sqs_queue.work["answer"].arn]}
 ]
 # Answer worker reads roles, retrieves evidence, invokes Bedrock and replies.
 answer = [
  {Effect="Allow",Action=["sqs:ReceiveMessage","sqs:DeleteMessage","sqs:GetQueueAttributes"],Resource=[aws_sqs_queue.work["answer"].arn]},
  {Effect="Allow",Action=["dynamodb:GetItem"],Resource=[aws_dynamodb_table.state.arn]},
  {Effect="Allow",Action=["secretsmanager:GetSecretValue"],Resource=[aws_secretsmanager_secret.integration["slack"].arn]},
  {Effect="Allow",Action=["bedrock:InvokeModel"],Resource=local.bedrock_arns}
 ]
 # Indexer reads documents, updates revision records and writes vector passages.
 indexer = [
  {Effect="Allow",Action=["sqs:ReceiveMessage","sqs:DeleteMessage","sqs:GetQueueAttributes"],Resource=[aws_sqs_queue.work["indexer"].arn]},
  {Effect="Allow",Action=["s3:GetObject","s3:GetObjectVersion"],Resource=["${aws_s3_bucket.docs.arn}/*"]},
  {Effect="Allow",Action=["dynamodb:GetItem","dynamodb:PutItem"],Resource=[aws_dynamodb_table.state.arn]},
  {Effect="Allow",Action=["bedrock:InvokeModel"],Resource=local.bedrock_arns}
 ]
 # Jira worker reads its secret and writes synchronized documents.
 jira = [
  {Effect="Allow",Action=["secretsmanager:GetSecretValue"],Resource=[aws_secretsmanager_secret.integration["jira"].arn]},
  {Effect="Allow",Action=["s3:PutObject"],Resource=["${aws_s3_bucket.docs.arn}/jira/*"]}
 ]
 }
}
# Attach role-specific runtime permissions.
resource "aws_iam_role_policy" "runtime" {
 for_each = local.functions
 role = aws_iam_role.lambda[each.key].id
 policy = jsonencode({Version="2012-10-17",Statement=concat(local.statements[each.key], var.enable_opensearch && contains(["answer","indexer"],each.key) ? [{Effect="Allow",Action=["aoss:APIAccessAll"],Resource=[aws_opensearchserverless_collection.vectors[0].arn]}] : [])})
}
# Package Python source into a Lambda deployment ZIP.
data "archive_file" "app" {
 type = "zip"
 source_dir = "${path.module}/../app"
 output_path = "${path.module}/app.zip"
}
# Create log groups with bounded retention.
resource "aws_cloudwatch_log_group" "lambda" {
 for_each = local.functions
 name = "/aws/lambda/${var.name}-${each.key}"
 retention_in_days = 14
}
# Deploy four handlers from the same package with distinct roles and entry points.
resource "aws_lambda_function" "app" {
 for_each = local.functions
 function_name = "${var.name}-${each.key}"
 role = aws_iam_role.lambda[each.key].arn
 runtime = "python3.12"
 # Each module has a same-named entry point, e.g. ingress.ingress.
 handler = "${each.key}.${each.key}"
 filename = data.archive_file.app.output_path
 source_code_hash = data.archive_file.app.output_base64sha256
 timeout = each.key == "ingress" ? 5 : 120
 memory_size = 512
 # Pass resource identifiers and secret ARNs rather than actual credentials.
 environment {
  variables = {
   TABLE = aws_dynamodb_table.state.name
   BUCKET = aws_s3_bucket.docs.id
   SEARCH = var.enable_opensearch ? aws_opensearchserverless_collection.vectors[0].collection_endpoint : "disabled"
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
# Connect each work queue to its matching Lambda consumer.
resource "aws_lambda_event_source_mapping" "queue" {
 for_each = local.queues
 event_source_arn = aws_sqs_queue.work[each.key].arn
 function_name = aws_lambda_function.app[each.key].arn
 enabled = var.enable_opensearch
 batch_size = 1
}
# Expose an HTTPS entry point for Slack.
resource "aws_apigatewayv2_api" "slack" {
 name = var.name
 protocol_type = "HTTP"
}
# Forward API requests to the ingress Lambda.
resource "aws_apigatewayv2_integration" "slack" {
 api_id = aws_apigatewayv2_api.slack.id
 integration_type = "AWS_PROXY"
 integration_uri = aws_lambda_function.app["ingress"].invoke_arn
 payload_format_version = "2.0"
}
# Accept POST requests at the Slack command path.
resource "aws_apigatewayv2_route" "slack" {
 api_id = aws_apigatewayv2_api.slack.id
 count = var.enable_opensearch ? 1 : 0
 route_key = "POST /slack/commands"
 target = "integrations/${aws_apigatewayv2_integration.slack.id}"
}
# Automatically deploy routes and throttle requests.
resource "aws_apigatewayv2_stage" "default" {
 api_id = aws_apigatewayv2_api.slack.id
 name = "$default"
 auto_deploy = true
 default_route_settings {
  throttling_burst_limit = 20
  throttling_rate_limit = 10
 }
}
# Permit API Gateway to invoke the ingress function.
resource "aws_lambda_permission" "api" {
 statement_id = "AllowGateway"
 action = "lambda:InvokeFunction"
 function_name = aws_lambda_function.app["ingress"].function_name
 principal = "apigateway.amazonaws.com"
 source_arn = "${aws_apigatewayv2_api.slack.execution_arn}/*/POST/slack/commands"
}
# Give EventBridge Scheduler an execution identity.
resource "aws_iam_role" "scheduler" {
 name = "${var.name}-scheduler"
 assume_role_policy = jsonencode({Version="2012-10-17",Statement=[{Effect="Allow",Principal={Service="scheduler.amazonaws.com"},Action="sts:AssumeRole"}]})
}
# Limit scheduler invocation permission to the Jira worker.
resource "aws_iam_role_policy" "scheduler" {
 role = aws_iam_role.scheduler.id
 policy = jsonencode({Version="2012-10-17",Statement=[{Effect="Allow",Action="lambda:InvokeFunction",Resource=aws_lambda_function.app["jira"].arn}]})
}
# Run hourly Jira synchronization once enabled; start disabled until credentials are configured.
resource "aws_scheduler_schedule" "jira" {
 name = "${var.name}-jira"
 schedule_expression = "rate(1 hour)"
 state = var.enable_opensearch && var.enable_jira_sync ? "ENABLED" : "DISABLED"
 flexible_time_window {
  mode = "OFF"
 }
 target {
  arn = aws_lambda_function.app["jira"].arn
  role_arn = aws_iam_role.scheduler.arn
 }
 depends_on = [aws_iam_role_policy.scheduler]
}

# Default to normal operation; set false in terraform.tfvars to remove search capacity.
variable "enable_opensearch" {
 type = bool
 default = true
}
variable "enable_jira_sync" {
 type = bool
 default = false
}

moved {
 from = aws_opensearchserverless_security_policy.encryption
 to = aws_opensearchserverless_security_policy.encryption[0]
}

moved {
 from = aws_opensearchserverless_security_policy.network
 to = aws_opensearchserverless_security_policy.network[0]
}

moved {
 from = aws_opensearchserverless_collection.vectors
 to = aws_opensearchserverless_collection.vectors[0]
}

moved {
 from = aws_opensearchserverless_access_policy.data
 to = aws_opensearchserverless_access_policy.data[0]
}

moved {
 from = aws_apigatewayv2_route.slack
 to = aws_apigatewayv2_route.slack[0]
}
