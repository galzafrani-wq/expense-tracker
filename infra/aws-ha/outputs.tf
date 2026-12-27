output "app_url" {
  description = "Where users reach the app, from anywhere"
  value       = local.https_enabled ? "https://${var.domain_name}" : "http://${aws_lb.main.dns_name}"
}

output "alb_dns_name" {
  value = aws_lb.main.dns_name
}

output "node_instance_ids" {
  description = "For AWS Systems Manager sessions (no SSH)"
  value       = aws_instance.node[*].id
}

output "node_zones" {
  value = { for n in aws_instance.node : n.tags.Name => n.availability_zone }
}

output "db_endpoint" {
  description = "RDS address used by the app (private, reachable only from the nodes)"
  value       = aws_db_instance.main.address
}

output "db_secret_arn" {
  description = "Secrets Manager secret that holds the RDS master password"
  value       = aws_db_instance.main.master_user_secret[0].secret_arn
}

output "etcd_snapshot_bucket" {
  value = aws_s3_bucket.etcd_snapshots.id
}

output "backup_vault" {
  value = aws_backup_vault.main.name
}

output "region" {
  value = var.aws_region
}
