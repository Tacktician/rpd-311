output "cluster_name" { value = aws_eks_cluster.main.name }
output "region" { value = var.region }
output "kubeconfig_command" { value = "aws eks update-kubeconfig --name ${aws_eks_cluster.main.name} --region ${var.region}" }
output "proxy_role_arn" {
  description = "Goes in the Helm values as serviceAccount.annotations eks.amazonaws.com/role-arn."
  value       = aws_iam_role.proxy.arn
}
output "audit_bucket" { value = module.audit.bucket }
output "image_mirror" { value = var.create_image_mirror ? module.mirror[0].repository_url : "" }
output "namespace" { value = var.namespace }
output "service_account" { value = var.service_account }
output "secrets_prefix" { value = var.secrets_prefix }
output "secrets_kms_key_arn" { value = local.secrets_kms_key_arn }
