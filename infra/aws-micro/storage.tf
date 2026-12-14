resource "aws_s3_bucket" "photos" {
  count         = var.existing_photo_bucket_name == null ? 1 : 0
  bucket_prefix = "${substr(local.name, 0, 29)}-photos-"
  force_destroy = false
  lifecycle { prevent_destroy = true }
}

resource "aws_s3_bucket_public_access_block" "photos" {
  count                   = var.existing_photo_bucket_name == null ? 1 : 0
  bucket                  = aws_s3_bucket.photos[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "photos" {
  count  = var.existing_photo_bucket_name == null ? 1 : 0
  bucket = aws_s3_bucket.photos[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "photos" {
  count  = var.existing_photo_bucket_name == null ? 1 : 0
  bucket = aws_s3_bucket.photos[0].id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "photos" {
  count  = var.existing_photo_bucket_name == null ? 1 : 0
  bucket = aws_s3_bucket.photos[0].id
  rule {
    id     = "abandoned-staging"
    status = "Enabled"
    filter { prefix = "staging/" }
    expiration { days = 7 }
    noncurrent_version_expiration { noncurrent_days = 7 }
  }
  rule {
    id     = "abandoned-reviews"
    status = "Enabled"
    filter { prefix = "reviews/" }
    expiration { days = 7 }
    noncurrent_version_expiration { noncurrent_days = 7 }
  }
  rule {
    id     = "migration-staging"
    status = "Enabled"
    filter { prefix = "migration-staging/" }
    expiration { days = 7 }
    noncurrent_version_expiration { noncurrent_days = 7 }
  }
}

resource "aws_secretsmanager_secret" "admin" {
  count                   = var.existing_admin_secret_name == null ? 1 : 0
  name                    = "${local.name}/admin-secret"
  recovery_window_in_days = 30
  lifecycle { prevent_destroy = true }
}

resource "aws_secretsmanager_secret_version" "admin" {
  count                    = var.existing_admin_secret_name == null ? 1 : 0
  secret_id                = aws_secretsmanager_secret.admin[0].id
  secret_string_wo         = var.admin_secret
  secret_string_wo_version = var.admin_secret_version
}

resource "aws_ecr_repository" "project" {
  count                = var.existing_ecr_repository_name == null ? 1 : 0
  name                 = local.name
  image_tag_mutability = "IMMUTABLE"
  force_delete         = false
  image_scanning_configuration { scan_on_push = true }
  lifecycle { prevent_destroy = true }
}
