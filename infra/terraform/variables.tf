variable "project_name" {
  description = "Prefix for all resource names"
  type        = string
  default     = "expense-tracker"
}

variable "aws_region" {
  description = "AWS region to deploy into"
  type        = string
  default     = "eu-central-1"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  description = "CIDR block for the public subnet"
  type        = string
  default     = "10.0.1.0/24"
}

variable "instance_type" {
  description = "EC2 size. t3.medium (4 GB RAM) is enough for k3s + ArgoCD + Prometheus/Grafana"
  type        = string
  default     = "t3.medium"
}

variable "root_volume_size" {
  description = "Root disk size in GB"
  type        = number
  default     = 30
}

variable "ssh_public_key_path" {
  description = "Path to your SSH public key"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "admin_cidr" {
  description = "Your public IP in CIDR form (e.g. 1.2.3.4/32). Only this IP can reach SSH and the Kubernetes API"
  type        = string

  validation {
    condition     = can(cidrhost(var.admin_cidr, 0)) && var.admin_cidr != "0.0.0.0/0"
    error_message = "admin_cidr must be a valid CIDR and must not be 0.0.0.0/0 (do not open SSH to the world)."
  }
}
