variable "region" {
  type    = string
  default = "us-east-2"
}

variable "name" {
  description = "Prefix for every resource, and the cluster name."
  type        = string
  default     = "passport"
}

variable "kubernetes_version" {
  type    = string
  default = "1.32"
}

variable "vpc_cidr" {
  type    = string
  default = "10.60.0.0/16"
}

variable "node_instance_types" {
  type    = list(string)
  default = ["t3.medium"]
}

variable "node_count" {
  description = "Nodes at steady state. The chart runs 2 proxy replicas, so use at least 2."
  type        = number
  default     = 2
}

variable "admin_principal_arns" {
  description = "IAM principals that get cluster-admin, so kubectl works for your team. The creator is always an admin."
  type        = list(string)
  default     = []
}

variable "cluster_endpoint_public_access_cidrs" {
  description = "Who can reach the Kubernetes API. Narrow this to your office or VPN range."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "namespace" {
  description = "Kubernetes namespace the proxy runs in. The course uses 'passport'."
  type        = string
  default     = "passport"
}

variable "service_account" {
  description = "Service account the Helm release uses. The role below trusts only this one."
  type        = string
  default     = "passport-proxy"
}

variable "secrets_prefix" {
  description = "The proxy may read AWS Secrets Manager secrets whose names start with this. Matches vault.aws.pathPrefix."
  type        = string
  default     = "passport/"
}

variable "audit_retention_days" {
  type    = number
  default = 365
}

variable "audit_force_destroy" {
  description = "Allow destroy to delete the audit bucket with its contents. Leave false."
  type        = bool
  default     = false
}

variable "create_image_mirror" {
  description = "Create an ECR repository for the proxy image."
  type        = bool
  default     = true
}

variable "secrets_kms_key_arn" {
  description = "Existing KMS key that encrypts your Secrets Manager secrets. The proxy role gets kms:Decrypt on it. Leave empty if the secrets use the AWS-managed key (aws/secretsmanager)."
  type        = string
  default     = ""
}

variable "create_secrets_kms_key" {
  description = "Create a customer-managed KMS key for the secrets (rotation on). Ignored when secrets_kms_key_arn is set."
  type        = bool
  default     = false
}
