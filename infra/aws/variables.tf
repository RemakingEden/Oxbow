variable "project_slug" {
  type        = string
  description = "Lowercase project identifier, unique in this AWS account."
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,25}[a-z0-9]$", var.project_slug))
    error_message = "Use 3-27 lowercase letters, numbers, and hyphens; start with a letter and end with a letter or number."
  }
}

variable "aws_region" {
  type = string
  validation {
    condition     = can(regex("^[a-z]{2}(?:-gov)?-[a-z]+-[0-9]+$", var.aws_region))
    error_message = "Set a valid AWS region such as eu-west-2."
  }
}

variable "project_domain" {
  type = string
  validation {
    condition     = can(regex("^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?){2,}$", var.project_domain))
    error_message = "Use a lowercase subdomain such as photos.example.org."
  }
}

variable "route53_zone_id" {
  type    = string
  default = null
}

variable "image_uri" {
  type        = string
  description = "Immutable ECR image URI with a tag or digest, built from backend/Dockerfile."
}
variable "worker_image_uri" { type = string }
variable "migration_image_uri" { type = string }
variable "active_db_name" {
  type    = string
  default = "arta"
  validation {
    condition     = can(regex("^[a-z][a-z0-9_]{2,62}$", var.active_db_name))
    error_message = "active_db_name must be a safe PostgreSQL database name."
  }
}
variable "stabilisation_enabled" { type = bool }
variable "stabilisation_methods" { type = string }
variable "stabilisation_default" { type = string }
variable "stabilisation_only_default" {
  type    = bool
  default = false
}

variable "monthly_budget_usd" {
  type    = number
  default = 30
  validation {
    condition     = var.monthly_budget_usd >= 5 && var.monthly_budget_usd <= 10000
    error_message = "Budget must be between 5 and 10000 USD."
  }
}

variable "budget_email" {
  type = string
  validation {
    condition     = can(regex("^[^@]+@[^@]+\\.[^@]+$", var.budget_email))
    error_message = "Set a budget notification email."
  }
}

variable "max_instances" {
  type    = number
  default = 2
  validation {
    condition     = var.max_instances >= 1 && var.max_instances <= 10 && floor(var.max_instances) == var.max_instances
    error_message = "max_instances must be an integer from 1 to 10."
  }
}

variable "max_acu" {
  type    = number
  default = 2
  validation {
    condition     = var.max_acu >= 1 && var.max_acu <= 16 && floor(var.max_acu * 2) == var.max_acu * 2
    error_message = "max_acu must be 1-16 in half-ACU steps."
  }
}

variable "admin_secret" {
  type      = string
  sensitive = true
  ephemeral = true
  validation {
    condition     = can(regex("^[a-fA-F0-9]{64}$", var.admin_secret))
    error_message = "ADMIN_SECRET must be 64 hexadecimal characters."
  }
}

variable "admin_secret_version" {
  type        = number
  default     = 1
  description = "Increase when ADMIN_SECRET changes to write a new Secrets Manager version."
  validation {
    condition     = var.admin_secret_version >= 1 && floor(var.admin_secret_version) == var.admin_secret_version
    error_message = "admin_secret_version must be a positive integer."
  }
}

variable "project_name" { type = string }
variable "map_tile_url" { type = string }
variable "map_attribution" { type = string }
variable "allow_visitor_spot_creation" { type = bool }
variable "project_daily_upload_count" { type = number }
variable "project_daily_upload_bytes" { type = number }
variable "spot_daily_upload_count" { type = number }
variable "spot_daily_upload_bytes" { type = number }
variable "spot_min_publication_interval_seconds" {
  type    = number
  default = 3600
  validation {
    condition     = var.spot_min_publication_interval_seconds >= 0 && var.spot_min_publication_interval_seconds <= 604800
    error_message = "The spot publication interval must be between 0 and 604800 seconds."
  }
}
variable "spot_removal_days" {
  type    = number
  default = 30
  validation {
    condition     = var.spot_removal_days >= 1 && var.spot_removal_days <= 3650
    error_message = "The spot removal window must be between 1 and 3650 days."
  }
}
variable "upload_image_compression" { type = bool }
variable "upload_image_max_edge" { type = number }
variable "upload_image_quality" { type = number }
variable "upload_image_max_bytes" { type = number }

variable "enable_ip_rate_limit" {
  type        = bool
  default     = true
  description = "Adds WAF monthly charges; blocks each IP after ip_requests_per_5_minutes."
}

variable "ip_requests_per_5_minutes" {
  type    = number
  default = 1000
  validation {
    condition     = var.ip_requests_per_5_minutes >= 100 && var.ip_requests_per_5_minutes <= 100000
    error_message = "IP limit must be between 100 and 100000 requests per five minutes."
  }
}
