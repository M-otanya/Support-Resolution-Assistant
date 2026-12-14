# Region for infrastructure and Bedrock model calls.
variable "region" {
  default = "us-east-1"
}
# Shared resource naming prefix; changing it may replace resources.
variable "name" {
  default = "support-rag-developer"
}
# Trusted Slack team ID used to reject other workspaces.
variable "workspace_id" {
  type = string
}
# Generation model; verify availability in the chosen region.
variable "model_id" {
  default = "amazon.nova-lite-v1:0"
}
# Jira project key used to scope ticket ingestion.
variable "jira_project" {
  type = string
}
