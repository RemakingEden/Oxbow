data "aws_caller_identity" "current" {}
data "aws_availability_zones" "available" {
  state = "available"
}

locals {
  name = "arta-${var.project_slug}"
  tags = { Project = var.project_slug }
}
