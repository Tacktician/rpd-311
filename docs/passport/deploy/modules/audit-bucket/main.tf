# The S3 bucket the proxy writes its audit log to. The proxy console reads the same bucket,
# so this is also where the secrets audit comes from. Private, versioned, encrypted.

variable "name" {
  description = "Bucket name. Must be globally unique."
  type        = string
}

variable "retention_days" {
  description = "Delete audit objects after this many days. 0 keeps them forever."
  type        = number
  default     = 365
}

variable "force_destroy" {
  description = "Let terraform destroy delete the bucket even when it holds audit data. Leave false so teardown cannot erase the audit trail."
  type        = bool
  default     = false
}

resource "aws_s3_bucket" "audit" {
  bucket        = var.name
  force_destroy = var.force_destroy
}

resource "aws_s3_bucket_public_access_block" "audit" {
  bucket                  = aws_s3_bucket.audit.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_versioning" "audit" {
  bucket = aws_s3_bucket.audit.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "audit" {
  count  = var.retention_days > 0 ? 1 : 0
  bucket = aws_s3_bucket.audit.id
  rule {
    id     = "expire-audit"
    status = "Enabled"
    filter {}
    expiration { days = var.retention_days }
    noncurrent_version_expiration { noncurrent_days = 30 }
  }
}

# Attach this to whatever identity runs the proxy: the proxy writes audit objects, and the
# console reads them back.
data "aws_iam_policy_document" "audit_rw" {
  statement {
    actions   = ["s3:PutObject", "s3:GetObject"]
    resources = ["${aws_s3_bucket.audit.arn}/*"]
  }
  statement {
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = [aws_s3_bucket.audit.arn]
  }
}

output "bucket" { value = aws_s3_bucket.audit.bucket }
output "arn" { value = aws_s3_bucket.audit.arn }
output "policy_json" { value = data.aws_iam_policy_document.audit_rw.json }
