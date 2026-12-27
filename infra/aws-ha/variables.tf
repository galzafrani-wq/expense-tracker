variable "project_name" {
  description = "Prefix for all resource names"
  type        = string
  default     = "expense-tracker"
}

variable "aws_region" {
  description = "Your AWS project's Region. In the new AWS experience a project can only create resources in its own Region."
  type        = string
  default     = "eu-north-1"
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

# ------------------------------------------------------------------ cluster nodes

variable "node_count" {
  description = "Number of k3s server nodes. Keep it odd (3) so etcd keeps quorum when one node or zone is lost."
  type        = number
  default     = 3

  validation {
    condition     = var.node_count >= 3 && var.node_count % 2 == 1
    error_message = "node_count must be an odd number of at least 3 (etcd quorum)."
  }
}

variable "node_instance_type" {
  description = "EC2 size of each node. t3.medium = 2 vCPU / 4 GB."
  type        = string
  default     = "t3.medium"
}

variable "node_disk_gb" {
  type    = number
  default = 30
}

variable "k3s_channel" {
  description = "k3s release channel (stable, latest) or an exact version such as v1.33.5+k3s1"
  type        = string
  default     = "stable"
}

# ------------------------------------------------------------------ database

variable "db_instance_class" {
  description = "RDS instance size. db.t4g.micro is the smallest that supports Multi-AZ."
  type        = string
  default     = "db.t4g.micro"
}

variable "db_multi_az" {
  description = "Keep a synchronous standby in another Availability Zone with automatic failover (the database DR)."
  type        = bool
  default     = true
}

variable "db_backup_retention_days" {
  description = "RDS automated backups / point-in-time restore window"
  type        = number
  default     = 7
}

variable "db_deletion_protection" {
  description = "Block accidental deletion of the database. Set to false before `terraform destroy`."
  type        = bool
  default     = true
}

# ------------------------------------------------------------------ public access

variable "domain_name" {
  description = "Optional. A name such as app.example.com in a Route 53 hosted zone you own. When set, the site is served over HTTPS (free ACM certificate) and HTTP redirects to it. Empty = HTTP only on the load balancer's address."
  type        = string
  default     = ""
}

variable "route53_zone_name" {
  description = "The Route 53 hosted zone that contains domain_name, e.g. example.com. Required when domain_name is set."
  type        = string
  default     = ""
}

variable "enable_waf" {
  description = "AWS WAF in front of the load balancer: AWS managed rules for common web attacks, known bad inputs, bad IP reputation, and per-IP rate limiting."
  type        = bool
  default     = true
}

variable "waf_rate_limit" {
  description = "Max requests per IP in a 5-minute window before WAF blocks it"
  type        = number
  default     = 2000
}

# ------------------------------------------------------------------ cost and backups

variable "monthly_budget_usd" {
  description = "Monthly cost budget. Alerts are emailed at 50%, 80% and 100% of actual spend, and when the forecast exceeds 100%."
  type        = number
  default     = 250
}

variable "alert_email" {
  description = "Email address for budget alerts. Set it in terraform.tfvars (git-ignored), not in code."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.alert_email))
    error_message = "alert_email must be a valid email address."
  }
}

variable "backup_daily_retention_days" {
  type    = number
  default = 14
}

variable "backup_weekly_retention_days" {
  type    = number
  default = 56
}

variable "flow_log_retention_days" {
  type    = number
  default = 14
}
