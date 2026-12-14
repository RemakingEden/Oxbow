variable "project_slug" {
  type = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,25}[a-z0-9]$", var.project_slug))
    error_message = "Use a 3-27 character lowercase project slug."
  }
}

variable "aws_region" {
  type = string
  validation {
    condition     = can(regex("^[a-z]{2}-(?:gov-)?[a-z]+-[0-9]+$", var.aws_region))
    error_message = "Set a valid AWS region, such as eu-west-2."
  }
}

variable "project_domain" {
  type = string
  validation {
    condition     = can(regex("^[a-z0-9-]+(?:\\.[a-z0-9-]+){2,}$", var.project_domain))
    error_message = "Use a lowercase subdomain such as photos.example.org."
  }
}

variable "purpose_tag" {
  type    = string
  default = "micro-project"
}

variable "security_group_description" {
  type    = string
  default = null
}

variable "route53_zone_id" {
  type    = string
  default = null
}

variable "existing_vpc_id" {
  type        = string
  default     = null
  description = "Use an existing VPC when migrating a project; otherwise create a small public VPC."
}

variable "existing_public_subnet_id" {
  type        = string
  default     = null
  description = "Required with existing_vpc_id."
  validation {
    condition     = (var.existing_vpc_id == null) == (var.existing_public_subnet_id == null)
    error_message = "Set both existing VPC and subnet IDs, or neither."
  }
}

variable "existing_photo_bucket_name" {
  type    = string
  default = null
}

variable "backup_bucket_name" {
  type        = string
  default     = null
  description = "Use the already managed backup bucket name when adopting an existing micro deployment."
}

variable "existing_admin_secret_name" {
  type    = string
  default = null
}

variable "admin_secret" {
  type      = string
  sensitive = true
  ephemeral = true
  default   = null
  validation {
    condition     = var.admin_secret == null || can(regex("^[a-fA-F0-9]{64}$", var.admin_secret))
    error_message = "ADMIN_SECRET must be 64 hexadecimal characters."
  }
}

variable "admin_secret_version" {
  type    = number
  default = 1
}

variable "existing_ecr_repository_name" {
  type    = string
  default = null
}

variable "instance_type" {
  type    = string
  default = "t4g.micro"
  validation {
    condition     = contains(["t4g.micro", "t4g.small", "t4g.medium"], var.instance_type)
    error_message = "Use an ARM T4g micro, small, or medium instance."
  }
}

variable "root_volume_gib" {
  type    = number
  default = 30
  validation {
    condition     = var.root_volume_gib >= 20 && var.root_volume_gib <= 100 && floor(var.root_volume_gib) == var.root_volume_gib
    error_message = "Root volume must be 20-100 GiB."
  }
}
