resource "aws_vpc" "project" {
  count                = var.existing_vpc_id == null ? 1 : 0
  cidr_block           = "10.88.0.0/16"
  enable_dns_hostnames = true
  tags                 = { Name = "${local.name}-micro" }
}

resource "aws_internet_gateway" "project" {
  count  = var.existing_vpc_id == null ? 1 : 0
  vpc_id = aws_vpc.project[0].id
  tags   = { Name = "${local.name}-micro" }
}

resource "aws_subnet" "public" {
  count                   = var.existing_public_subnet_id == null ? 1 : 0
  vpc_id                  = aws_vpc.project[0].id
  cidr_block              = "10.88.1.0/24"
  map_public_ip_on_launch = true
  availability_zone       = data.aws_availability_zones.available.names[0]
  tags                    = { Name = "${local.name}-micro-public" }
}

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_route_table" "public" {
  count  = var.existing_vpc_id == null ? 1 : 0
  vpc_id = aws_vpc.project[0].id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.project[0].id
  }
  tags = { Name = "${local.name}-micro-public" }
}

resource "aws_route_table_association" "public" {
  count          = var.existing_vpc_id == null ? 1 : 0
  subnet_id      = aws_subnet.public[0].id
  route_table_id = aws_route_table.public[0].id
}

resource "aws_vpc_endpoint" "s3" {
  count             = var.existing_vpc_id == null ? 1 : 0
  vpc_id            = aws_vpc.project[0].id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.public[0].id]
}

resource "aws_route53_record" "project" {
  count   = var.route53_zone_id == null ? 0 : 1
  zone_id = var.route53_zone_id
  name    = var.project_domain
  type    = "A"
  ttl     = 60
  records = [aws_eip.project.public_ip]
}
