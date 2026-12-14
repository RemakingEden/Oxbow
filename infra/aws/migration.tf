resource "aws_iam_role" "migration" {
  name               = "${local.name}-migration"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

resource "aws_iam_role_policy" "migration_s3" {
  name = "${local.name}-migration-s3"
  role = aws_iam_role.migration.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.photos.arn
        Condition = {
          StringLike = { "s3:prefix" = ["migration-staging/*"] }
        }
      },
      {
        Effect = "Allow"
        Action = ["s3:GetObject", "s3:PutObject"]
        Resource = [
          "${aws_s3_bucket.photos.arn}/migration-staging/*",
          "${aws_s3_bucket.photos.arn}/originals/*",
          "${aws_s3_bucket.photos.arn}/stabilised/*"
        ]
      }
    ]
  })
}

resource "aws_ecs_task_definition" "migration" {
  family                   = "${local.name}-migration"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  runtime_platform {
    cpu_architecture        = "ARM64"
    operating_system_family = "LINUX"
  }
  cpu    = "1024"
  memory = "4096"
  ephemeral_storage { size_in_gib = 21 }
  execution_role_arn = aws_iam_role.execution.arn
  task_role_arn      = aws_iam_role.migration.arn
  container_definitions = jsonencode([{
    name      = "migration"
    image     = var.migration_image_uri
    essential = true
    environment = [for name, value in {
      MIGRATION_BUCKET = aws_s3_bucket.photos.bucket
      DB_HOST          = aws_rds_cluster.project.endpoint
    } : { name = name, value = value }]
    secrets = [{ name = "DATABASE_CREDENTIALS", valueFrom = aws_rds_cluster.project.master_user_secret[0].secret_arn }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "migration"
      }
    }
  }])
  depends_on = [aws_iam_role_policy_attachment.execution, aws_iam_role_policy.execution_secrets,
  aws_iam_role_policy.migration_s3, aws_rds_cluster_instance.writer]
}
