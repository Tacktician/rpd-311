# A private ECR repository to mirror the Passport proxy image into, so clusters and tasks pull
# from your own registry instead of ociregistry.usepassport.ai. Optional: the registry key
# works from any cluster, but a mirror removes the runtime dependency and the pull secret.

variable "name" {
  description = "Repository name."
  type        = string
}

variable "force_delete" {
  description = "Delete the repository on destroy even if it holds images."
  type        = bool
  default     = true
}

resource "aws_ecr_repository" "proxy" {
  name                 = var.name
  image_tag_mutability = "IMMUTABLE" # a tag cannot be overwritten; mirror a pinned version tag, not latest
  force_delete         = var.force_delete
  image_scanning_configuration { scan_on_push = true }
  encryption_configuration { encryption_type = "AES256" }
}

resource "aws_ecr_lifecycle_policy" "proxy" {
  repository = aws_ecr_repository.proxy.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 10 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 10 }
      action       = { type = "expire" }
    }]
  })
}

output "repository_url" { value = aws_ecr_repository.proxy.repository_url }
output "repository_arn" { value = aws_ecr_repository.proxy.arn }
