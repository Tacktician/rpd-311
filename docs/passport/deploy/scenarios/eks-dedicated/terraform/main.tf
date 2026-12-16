module "audit" {
  source         = "../../../modules/audit-bucket"
  name           = "${var.name}-audit-${data.aws_caller_identity.current.account_id}-${var.region}"
  retention_days = var.audit_retention_days
  force_destroy  = var.audit_force_destroy
}

module "mirror" {
  count  = var.create_image_mirror ? 1 : 0
  source = "../../../modules/image-mirror"
  name   = "${var.name}-proxy"
}
