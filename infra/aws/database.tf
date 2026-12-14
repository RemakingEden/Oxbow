resource "aws_db_subnet_group" "project" {
  name       = local.name
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_rds_cluster" "project" {
  cluster_identifier          = local.name
  engine                      = "aurora-postgresql"
  engine_version              = "16.15"
  engine_mode                 = "provisioned"
  database_name               = "arta"
  master_username             = "arta_admin"
  manage_master_user_password = true
  db_subnet_group_name        = aws_db_subnet_group.project.name
  vpc_security_group_ids      = [aws_security_group.database.id]
  storage_encrypted           = true
  backup_retention_period     = 7
  deletion_protection         = true
  skip_final_snapshot         = false
  final_snapshot_identifier   = "${local.name}-final"
  apply_immediately           = false
  serverlessv2_scaling_configuration {
    min_capacity             = 0
    max_capacity             = var.max_acu
    seconds_until_auto_pause = 300
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_rds_cluster_instance" "writer" {
  identifier          = "${local.name}-writer"
  cluster_identifier  = aws_rds_cluster.project.id
  instance_class      = "db.serverless"
  engine              = aws_rds_cluster.project.engine
  engine_version      = aws_rds_cluster.project.engine_version
  publicly_accessible = false
  lifecycle {
    prevent_destroy = true
  }
}
