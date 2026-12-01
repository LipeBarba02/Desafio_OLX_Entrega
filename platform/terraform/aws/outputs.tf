output "account_id" {
  value = data.aws_caller_identity.current.account_id
}

output "ecr_repositories" {
  value = { for k, r in aws_ecr_repository.service : k => r.repository_url }
}

output "ecs_cluster" {
  value = aws_ecs_cluster.main.name
}

output "snapshots_bucket" {
  value = aws_s3_bucket.snapshots.bucket
}
