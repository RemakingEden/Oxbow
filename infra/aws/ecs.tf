resource "aws_ecr_repository" "api" {
  name                 = local.name
  image_tag_mutability = "IMMUTABLE"
  image_scanning_configuration { scan_on_push = true }
  lifecycle { prevent_destroy = true }
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/ecs/${local.name}"
  retention_in_days = 14
}

resource "aws_ecs_cluster" "api" {
  name = local.name
}

locals {
  api_environment = {
    PHOTO_STORAGE                         = "s3"
    S3_BUCKET                             = aws_s3_bucket.photos.bucket
    AWS_REGION                            = var.aws_region
    DB_HOST                               = aws_rds_cluster.project.endpoint
    DB_NAME                               = var.active_db_name
    DATABASE_TIMEOUT_MS                   = "45000"
    PROJECT_NAME                          = var.project_name
    MAP_TILE_URL                          = var.map_tile_url
    MAP_ATTRIBUTION                       = var.map_attribution
    ALLOW_VISITOR_SPOT_CREATION           = tostring(var.allow_visitor_spot_creation)
    STABILISATION_ENABLED                 = tostring(var.stabilisation_enabled)
    STABILISATION_METHODS                 = var.stabilisation_methods
    STABILISATION_DEFAULT                 = var.stabilisation_default
    STABILISATION_ONLY_DEFAULT            = tostring(var.stabilisation_only_default)
    PROJECT_DAILY_UPLOAD_COUNT            = tostring(var.project_daily_upload_count)
    PROJECT_DAILY_UPLOAD_BYTES            = tostring(var.project_daily_upload_bytes)
    SPOT_DAILY_UPLOAD_COUNT               = tostring(var.spot_daily_upload_count)
    SPOT_DAILY_UPLOAD_BYTES               = tostring(var.spot_daily_upload_bytes)
    SPOT_MIN_PUBLICATION_INTERVAL_SECONDS = tostring(var.spot_min_publication_interval_seconds)
    SPOT_REMOVAL_DAYS                     = tostring(var.spot_removal_days)
    NUDITY_CHECK_ENABLED                  = "true"
    DISPLAY_IMAGE_COMPRESSION             = "false"
    UPLOAD_IMAGE_COMPRESSION              = tostring(var.upload_image_compression)
    UPLOAD_IMAGE_MAX_EDGE                 = tostring(var.upload_image_max_edge)
    UPLOAD_IMAGE_QUALITY                  = tostring(var.upload_image_quality)
    UPLOAD_IMAGE_MAX_BYTES                = tostring(var.upload_image_max_bytes)
    ADMIN_SECRET_VERSION                  = tostring(var.admin_secret_version)
  }
}

resource "aws_ecs_task_definition" "worker" {
  family                   = "${local.name}-worker"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "1024"
  memory                   = "4096"
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn
  container_definitions = jsonencode([{
    name      = "worker"
    image     = var.worker_image_uri
    essential = true
    environment = [for name, value in {
      PHOTO_STORAGE              = "s3"
      S3_BUCKET                  = aws_s3_bucket.photos.bucket
      AWS_REGION                 = var.aws_region
      DB_HOST                    = aws_rds_cluster.project.endpoint
      DB_NAME                    = var.active_db_name
      STABILISATION_ENABLED      = tostring(var.stabilisation_enabled)
      STABILISATION_METHODS      = var.stabilisation_methods
      STABILISATION_DEFAULT      = var.stabilisation_default
      STABILISATION_ONLY_DEFAULT = tostring(var.stabilisation_only_default)
    } : { name = name, value = value }]
    secrets = [{ name = "DATABASE_CREDENTIALS", valueFrom = aws_rds_cluster.project.master_user_secret[0].secret_arn }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "worker"
      }
    }
  }])
  depends_on = [aws_iam_role_policy_attachment.execution, aws_iam_role_policy.execution_secrets, aws_iam_role_policy.task_s3]
}

resource "aws_ecs_service" "worker" {
  name                               = "${local.name}-worker"
  cluster                            = aws_ecs_cluster.api.id
  task_definition                    = aws_ecs_task_definition.worker.arn
  launch_type                        = "FARGATE"
  desired_count                      = var.stabilisation_enabled ? 1 : 0
  wait_for_steady_state              = true
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = true
  }
  depends_on = [aws_vpc_endpoint.s3, aws_rds_cluster_instance.writer]
}

resource "aws_ecs_task_definition" "api" {
  family                   = local.name
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn
  container_definitions = jsonencode([{
    name         = "api"
    image        = var.image_uri
    essential    = true
    portMappings = [{ containerPort = 3000, protocol = "tcp" }]
    environment  = [for name, value in local.api_environment : { name = name, value = value }]
    secrets = [
      { name = "ADMIN_SECRET", valueFrom = aws_secretsmanager_secret.admin.arn },
      { name = "DATABASE_CREDENTIALS", valueFrom = aws_rds_cluster.project.master_user_secret[0].secret_arn }
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.api.name
        awslogs-region        = var.aws_region
        awslogs-stream-prefix = "api"
      }
    }
  }])
  depends_on = [aws_iam_role_policy_attachment.execution, aws_iam_role_policy.execution_secrets, aws_iam_role_policy.task_s3, aws_iam_role_policy.task_moderation, aws_secretsmanager_secret_version.admin]
}

resource "aws_ecs_service" "api" {
  name                               = local.name
  cluster                            = aws_ecs_cluster.api.id
  task_definition                    = aws_ecs_task_definition.api.arn
  launch_type                        = "FARGATE"
  desired_count                      = 1
  force_new_deployment               = true
  wait_for_steady_state              = true
  health_check_grace_period_seconds  = 180
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200
  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = true
  }
  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "api"
    container_port   = 3000
  }
  depends_on = [aws_lb_listener.https, aws_vpc_endpoint.s3, aws_rds_cluster_instance.writer]
}

resource "aws_appautoscaling_target" "api" {
  max_capacity       = var.max_instances
  min_capacity       = 1
  resource_id        = "service/${aws_ecs_cluster.api.name}/${aws_ecs_service.api.name}"
  scalable_dimension = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "cpu" {
  name               = "${local.name}-cpu"
  policy_type        = "TargetTrackingScaling"
  resource_id        = aws_appautoscaling_target.api.resource_id
  scalable_dimension = aws_appautoscaling_target.api.scalable_dimension
  service_namespace  = aws_appautoscaling_target.api.service_namespace
  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
    target_value = 70
  }
}
