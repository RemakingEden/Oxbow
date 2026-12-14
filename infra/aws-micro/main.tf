terraform {
  required_version = ">= 1.11.0, < 2.0.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
  backend "s3" {}
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Application = "Oxbow"
      Project     = var.project_slug
      Purpose     = var.purpose_tag
      ManagedBy   = "Terraform"
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

data "aws_secretsmanager_secret" "admin" {
  count = var.existing_admin_secret_name == null ? 0 : 1
  name  = var.existing_admin_secret_name
}

locals {
  name              = "arta-${var.project_slug}"
  vpc_id            = var.existing_vpc_id == null ? aws_vpc.project[0].id : var.existing_vpc_id
  public_subnet_id  = var.existing_public_subnet_id == null ? aws_subnet.public[0].id : var.existing_public_subnet_id
  photo_bucket_name = var.existing_photo_bucket_name == null ? aws_s3_bucket.photos[0].id : var.existing_photo_bucket_name
  admin_secret_arn  = var.existing_admin_secret_name == null ? aws_secretsmanager_secret.admin[0].arn : data.aws_secretsmanager_secret.admin[0].arn
  ecr_repository    = var.existing_ecr_repository_name == null ? aws_ecr_repository.project[0].name : var.existing_ecr_repository_name
}

resource "aws_iam_role" "instance" {
  name = "${local.name}-micro-instance"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "ecr" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_role_policy" "photos" {
  name = "${var.project_slug}-photo-bucket"
  role = aws_iam_role.instance.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:ListBucketVersions", "s3:GetBucketLocation"]
        Resource = "arn:aws:s3:::${local.photo_bucket_name}"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:DeleteObjectVersion"]
        Resource = "arn:aws:s3:::${local.photo_bucket_name}/*"
      }
    ]
  })
}

resource "aws_iam_role_policy" "moderation" {
  name = "${var.project_slug}-moderation"
  role = aws_iam_role.instance.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["rekognition:DetectModerationLabels"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_role_policy" "admin_secret" {
  name = "${var.project_slug}-admin-secret"
  role = aws_iam_role.instance.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = local.admin_secret_arn
    }]
  })
}

resource "aws_s3_bucket" "db_backups" {
  bucket        = var.backup_bucket_name
  bucket_prefix = var.backup_bucket_name == null ? "${substr(local.name, 0, 25)}-db-backups-" : null
  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_public_access_block" "db_backups" {
  bucket                  = aws_s3_bucket.db_backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "db_backups" {
  bucket = aws_s3_bucket.db_backups.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "db_backups" {
  bucket = aws_s3_bucket.db_backups.id
  rule {
    id     = "keep-30-days"
    status = "Enabled"
    filter {}
    expiration {
      days = 30
    }
  }
}

resource "aws_iam_role_policy" "db_backups" {
  name = "${var.project_slug}-db-backups"
  role = aws_iam_role.instance.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.db_backups.arn
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = "${aws_s3_bucket.db_backups.arn}/*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "instance" {
  name = "${local.name}-micro-instance"
  role = aws_iam_role.instance.name
}

resource "aws_security_group" "instance" {
  name        = "${local.name}-micro"
  description = coalesce(var.security_group_description, "HTTPS and HTTP for ${var.project_slug}; management via SSM")
  vpc_id      = local.vpc_id
  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_instance" "project" {
  ami                    = data.aws_ssm_parameter.al2023_arm64.value
  instance_type          = var.instance_type
  subnet_id              = local.public_subnet_id
  vpc_security_group_ids = [aws_security_group.instance.id]
  iam_instance_profile   = aws_iam_instance_profile.instance.name
  metadata_options {
    http_tokens                 = "required"
    http_endpoint               = "enabled"
    http_put_response_hop_limit = 2
  }
  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gib
    encrypted             = true
    delete_on_termination = false
  }
  user_data  = <<-EOF_USER
    #!/bin/bash
    set -euxo pipefail
    # An EIP can arrive after cloud-init starts when reusing a public subnet.
    for attempt in $(seq 1 30); do
      if dnf install -y docker; then
        break
      fi
      sleep 10
    done
    command -v docker
    systemctl enable --now docker
    if ! swapon --show | grep -q /swapfile; then
      fallocate -l 1G /swapfile
      chmod 600 /swapfile
      mkswap /swapfile
      swapon /swapfile
      echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi
  EOF_USER
  tags       = { Name = "${local.name}-micro" }
  depends_on = [aws_iam_role_policy_attachment.ssm, aws_iam_role_policy_attachment.ecr, aws_iam_role_policy.photos, aws_iam_role_policy.moderation, aws_iam_role_policy.admin_secret]
  lifecycle {
    prevent_destroy = true
    ignore_changes  = [ami, user_data]
  }
}

resource "aws_eip" "project" {
  domain = "vpc"
  tags   = { Name = "${local.name}-micro" }
}

resource "aws_eip_association" "project" {
  instance_id   = aws_instance.project.id
  allocation_id = aws_eip.project.id
}

output "instance_id" { value = aws_instance.project.id }
output "public_ip" { value = aws_eip.project.public_ip }
output "security_group_id" { value = aws_security_group.instance.id }
output "photo_bucket_name" { value = local.photo_bucket_name }
output "admin_secret_name" { value = var.existing_admin_secret_name == null ? aws_secretsmanager_secret.admin[0].name : var.existing_admin_secret_name }
output "ecr_repository_name" { value = local.ecr_repository }
output "backup_bucket_name" { value = aws_s3_bucket.db_backups.id }
