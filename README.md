# Support Resolution Assistant

**An event-driven, access-controlled Retrieval-Augmented Generation (RAG) system on AWS.**

![AWS](https://img.shields.io/badge/AWS-232F3E?logo=amazonwebservices&logoColor=white)
![Terraform](https://img.shields.io/badge/Terraform-844FBA?logo=terraform&logoColor=white)
![Python](https://img.shields.io/badge/Python-3776AB?logo=python&logoColor=white)
![Slack](https://img.shields.io/badge/Slack-4A154B?logo=slack&logoColor=white)
![Jira](https://img.shields.io/badge/Jira-0052CC?logo=jira&logoColor=white)

## Overview

Support teams often spend valuable time searching historical incidents, internal policies and troubleshooting guides. This solution brings that knowledge into Slack, combining resolved Jira tickets and curated documents with semantic and keyword retrieval to generate evidence-grounded answers.

The architecture separates document ingestion from question processing, allowing each workload to scale independently. Authorization is enforced before retrieval and checked again before response delivery.

## Architecture

![AWS RAG infrastructure architecture](docs/architecture.svg)

### 1. Knowledge ingestion

1. Amazon EventBridge Scheduler triggers a read-only Jira synchronization Lambda when enabled.
2. Resolved issues are exported to Amazon S3 alongside manually uploaded knowledge documents.
3. S3 change notifications enter an Amazon SQS queue.
4. The indexing Lambda chunks documents and generates vectors using Amazon Titan Text Embeddings V2.
5. Amazon OpenSearch stores searchable passages and vectors; DynamoDB tracks document revisions and access metadata.

### 2. Question processing

1. A user submits a question using the Slack slash command.
2. API Gateway invokes the ingress Lambda, which verifies the Slack request and queues the question.
3. The answer Lambda reads the job and resolves the user's role from DynamoDB.
4. OpenSearch performs vector and lexical retrieval. Reciprocal rank fusion combines results, and inactive or unauthorized revisions are excluded.
5. Up to six relevant passages are supplied to the configured Amazon Bedrock generation model.
6. Authorization is rechecked and the answer is delivered privately using Slack's ephemeral messaging API, with source references.

## Technology stack

| Component | Technology | Responsibility |
| --- | --- | --- |
| User interface | Slack | Questions and private responses |
| API | Amazon API Gateway | HTTP ingress |
| Compute | AWS Lambda / Python | Ingress, indexing, retrieval and Jira synchronization |
| Messaging | Amazon SQS | Asynchronous processing |
| Knowledge storage | Amazon S3 | Source documents |
| Retrieval | Amazon OpenSearch Serverless | Hybrid semantic and lexical search |
| AI | Amazon Bedrock | Titan V2 embeddings and answer generation |
| Authorization | Amazon DynamoDB | User roles and active document revisions |
| Scheduling | Amazon EventBridge Scheduler | Periodic Jira synchronization |
| Security | IAM / AWS Secrets Manager | Permissions and integration credentials |
| Observability | Amazon CloudWatch | Lambda execution logs |
| Infrastructure | Terraform | Repeatable provisioning |

## Security and access control

| Role | Approved documents | Restricted documents |
| --- | --- | --- |
| support | Allowed | Denied |
| engineering | Allowed | Allowed |
| Unregistered user | Denied | Denied |

Slack signatures are verified at ingress. Credentials are stored in Secrets Manager rather than source code. Retrieval is filtered by permitted groups, and document revision and role checks are repeated before delivery. Model instructions treat retrieved content as untrusted evidence; these instructions complement rather than replace application-level authorization.

## Repository structure

```text
.
├── app/
│   ├── ingress.py       # Slack request verification and queueing
│   ├── indexer.py       # Chunking, embeddings and indexing
│   ├── answer.py        # Authorization, retrieval and generation
│   ├── jira.py          # Read-only resolved issue synchronization
│   └── common.py        # Shared AWS clients and utilities
├── infra/
│   ├── main.tf
│   ├── variables.tf
│   ├── outputs.tf
│   ├── versions.tf
│   └── terraform.tfvars.example
├── samples/
│   ├── approved/
│   └── restricted/
├── docs/
│   └── architecture.svg
└── README.md
```

## Deployment

### Prerequisites

Terraform >= 1.6, AWS CLI, authenticated AWS credentials (prefer temporary credentials or SSO), access to the required Bedrock models, a Slack workspace and a Jira Cloud project.

```bash
git clone https://github.com/M-otanya/Support-Resolution-Assistant.git
cd Support-Resolution-Assistant/infra
```

Copy `terraform.tfvars.example` to `terraform.tfvars` and configure the AWS region, Slack workspace ID and Jira project key. Review the selected region and estimated costs before provisioning.

```bash
terraform init
terraform fmt
terraform validate
terraform plan
terraform apply
terraform output
```

### Integration configuration

| Integration | Secrets Manager JSON keys |
| --- | --- |
| Slack | signing_secret, bot_token |
| Jira | base_url, email, api_token |

Use the `secret_names` Terraform output to locate the secrets and replace placeholder values manually. Never commit credentials.

**Slack:** Create and install a Slack app with `commands` and `chat:write` bot scopes. Configure `/ask-support` using the `slack_command_url` output and add the app to the test channel.

**Jira:** Use a dedicated read-only account with Browse Projects permission and a project containing approved shared material. Enable the initially disabled scheduler only after configuring credentials. A subsequent Terraform apply can restore the disabled setting unless the configuration is updated.

**DynamoDB:** In the table identified by `state_table`, register a user with partition key `USER#<workspace ID>#<Slack user ID>` and string attribute `role` set to `support` or `engineering`.

### Upload and test

Upload UTF-8 Markdown or text files from the samples directory to the corresponding `approved/` or `restricted/` prefixes in the bucket identified by `documents_bucket`. Optional S3 metadata: `product-version`.

Wait for indexing and search visibility, then ask in Slack:

```text
/ask-support How do I reset a user's password?
```

Verify that the answer includes relevant source references. Test a restricted question with both roles and an unregistered user. Inspect CloudWatch logs, queue processing and DynamoDB document state to troubleshoot failures.

## Operational considerations

- OpenSearch Serverless can incur ongoing charges even during idle periods.
- The current implementation uses a public-network-reachable OpenSearch endpoint protected by IAM and data policies; private endpoints are preferable for production.
- Jira synchronization does not automatically reconcile reopened or deleted tickets. Withdraw the current S3 object and deactivate the corresponding DynamoDB document key when needed.
- Indexing is at-least-once; stale passages are filtered at retrieval, but stronger concurrency and deletion controls are needed.
- PDF parsing, an interactive source viewer and guaranteed Slack delivery are not implemented.
- The checked-in generation path uses Bedrock; external/custom LLM integration is not present in this revision.
- This is a development reference implementation, not a production-certified deployment. Live integration tests were not independently verified during this documentation update.

### Cleanup

Review the Terraform plan and preserve any required data before deleting resources. Empty all S3 object versions where required before destroying the stack.

```bash
terraform plan -destroy
terraform destroy
```

## References

- [Amazon Bedrock](https://docs.aws.amazon.com/bedrock/)
- [Amazon OpenSearch Serverless](https://docs.aws.amazon.com/opensearch-service/latest/developerguide/serverless.html)
- [AWS Lambda](https://docs.aws.amazon.com/lambda/)
- [Terraform AWS provider](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)
- [Slack API](https://api.slack.com/)
- [Jira Cloud REST API](https://developer.atlassian.com/cloud/jira/platform/rest/v3/intro/)
