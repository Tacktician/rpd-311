# Secrets Manager encrypts every secret with a KMS key. Most teams use a customer-managed key so they can
# control and audit who may decrypt. Either bring one (secrets_kms_key_arn) or let the kit create one.
resource "aws_kms_key" "secrets" {
  count                   = var.secrets_kms_key_arn == "" && var.create_secrets_kms_key ? 1 : 0
  description             = "${var.name} Passport secrets"
  enable_key_rotation     = true
  deletion_window_in_days = 7
}

resource "aws_kms_alias" "secrets" {
  count         = length(aws_kms_key.secrets)
  name          = "alias/${var.name}-secrets"
  target_key_id = aws_kms_key.secrets[0].key_id
}

locals {
  secrets_kms_key_arn = var.secrets_kms_key_arn != "" ? var.secrets_kms_key_arn : (length(aws_kms_key.secrets) > 0 ? aws_kms_key.secrets[0].arn : "")
}
