variable "region" {
 default = "us-east-1"
}
variable "name" {
 default = "support-rag-dev"
}
variable "workspace_id" {
 type = string
}
variable "model_id" {
 default = "amazon.nova-lite-v1:0"
}
variable "jira_project" {
 type = string
}
