# Support Resolution Assistant

An AWS RAG learning MVP for approval-workflow support. Slack /ask-support -> API Gateway -> ingress Lambda -> SQS -> answer Lambda -> DynamoDB role check -> OpenSearch hybrid retrieval -> Bedrock -> ephemeral Slack response. Jira read-only sync and S3 uploads feed a separate indexing queue and Titan V2 embeddings.

## Application structure

Each Lambda has its own Python module and entry point. Terraform still packages the entire app directory into a shared ZIP so all modules can import common.py.

| File | Lambda handler | Responsibility |
| --- | --- | --- |
| app/ingress.py | ingress.ingress | Verify Slack requests and queue questions |
| app/indexer.py | indexer.indexer | Read S3 documents, chunk, embed and index |
| app/answer.py | answer.answer | Authorize, retrieve, generate and respond |
| app/jira.py | jira.jira | Synchronize resolved Jira issues |
| app/common.py | Not a Lambda entry point | Shared AWS clients, secrets, HTTP, embeddings and search helpers |

Existing deployments can update with Terraform plan and apply; resource names and IAM roles are unchanged.

## Deployment
Install Terraform >=1.6 and AWS CLI; authenticate using AWS SSO or temporary credentials. In infra, copy terraform.tfvars.example to terraform.tfvars, set Slack workspace and Jira project, then terraform init, fmt, validate, plan and apply. Review costs first: OpenSearch Serverless can incur ongoing charges. No real credentials in Terraform.

Secrets Manager creates support-rag-dev/slack (signing_secret, bot_token) and support-rag-dev/jira (base_url, email, api_token). Replace REPLACE_ME manually in the console. Slack app needs commands and chat:write bot scopes, installation to the workspace, and membership in the test channel. Set slash command /ask-support to slack_command_url output. Jira API token must belong to a dedicated read-only account with Browse Projects permission. Use only a dedicated project containing approved shared material. Enable the disabled Jira scheduler in AWS only after configuring credentials; Terraform will restore disabled state on later apply unless updated.

DynamoDB state table: add pk USER#<workspace ID>#<Slack user ID> with string role support or engineering. Upload UTF-8 .txt or .md to approved/ or restricted/ prefixes; engineering can read both. S3 metadata product-version is optional. Wait for indexing and OpenSearch visibility. Ask a question in Slack. Do not put sensitive data in shared prefixes.

## Limitations
Development implementation, not production-ready: no live deployment or integration tests have been run. OpenSearch endpoint is public-network reachable but IAM/data-policy protected; production should use private endpoints. Jira sync does not reconcile reopened/deleted tickets; manually withdraw by deleting the S3 current object and deactivating its DynamoDB DOC# key. Only use approved demo data. Indexing is at-least-once and stale chunks remain physically indexed but are filtered against DynamoDB; concurrent updates and deletion need stronger transactional controls before production. No interactive View Source endpoint; citations are source keys and passage numbers. Slack ephemeral delivery is best effort. No PDF parsing. Scheduler is disabled initially. Use terraform destroy after emptying all S3 object versions when finished.
