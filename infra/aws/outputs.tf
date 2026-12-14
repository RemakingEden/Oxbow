output "bucket_name" {
  value = aws_s3_bucket.photos.bucket
}

output "migration_task_definition_arn" {
  value = aws_ecs_task_definition.migration.arn
}

output "ecs_cluster_arn" {
  value = aws_ecs_cluster.api.arn
}

output "migration_subnets" {
  value = aws_subnet.public[*].id
}

output "migration_security_group" {
  value = aws_security_group.app.id
}

output "database_endpoint" {
  value = aws_rds_cluster.project.endpoint
}

output "active_database_name" {
  value = var.active_db_name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.api.repository_url
}

output "service_url" {
  value = "https://${var.project_domain}"
}

output "certificate_status" {
  value = aws_acm_certificate.project.status
}

output "certificate_arn" {
  value = aws_acm_certificate.project.arn
}

output "validation_records" {
  value = [{ name = local.certificate_validation.resource_record_name, type = local.certificate_validation.resource_record_type, value = local.certificate_validation.resource_record_value }]
}

output "target_record" {
  value = { name = var.project_domain, type = "CNAME", value = aws_lb.api.dns_name }
}
