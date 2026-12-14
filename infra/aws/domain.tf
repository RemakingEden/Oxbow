resource "aws_acm_certificate" "project" {
  domain_name       = var.project_domain
  validation_method = "DNS"
  lifecycle { create_before_destroy = true }
}

locals {
  certificate_validation = one(aws_acm_certificate.project.domain_validation_options)
}

data "aws_route53_zone" "selected" {
  count   = var.route53_zone_id == null ? 0 : 1
  zone_id = var.route53_zone_id
}

resource "aws_route53_record" "validation" {
  count   = var.route53_zone_id == null ? 0 : 1
  zone_id = data.aws_route53_zone.selected[0].zone_id
  name    = local.certificate_validation.resource_record_name
  type    = local.certificate_validation.resource_record_type
  ttl     = 300
  records = [local.certificate_validation.resource_record_value]
  lifecycle {
    precondition {
      condition = !data.aws_route53_zone.selected[0].private_zone && endswith(
        var.project_domain,
        ".${trimsuffix(data.aws_route53_zone.selected[0].name, ".")}",
      )
      error_message = "Route 53 zone must be public and own the project subdomain."
    }
  }
}

resource "aws_acm_certificate_validation" "project" {
  certificate_arn         = aws_acm_certificate.project.arn
  validation_record_fqdns = var.route53_zone_id == null ? [] : [aws_route53_record.validation[0].fqdn]
}

resource "aws_lb" "api" {
  name               = local.name
  internal           = false
  load_balancer_type = "application"
  subnets            = aws_subnet.public[*].id
  security_groups    = [aws_security_group.load_balancer.id]
}

resource "aws_lb_target_group" "api" {
  name        = local.name
  port        = 3000
  protocol    = "HTTP"
  target_type = "ip"
  vpc_id      = aws_vpc.project.id
  health_check {
    path                = "/health/live"
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.api.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.project.certificate_arn
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }
}

resource "aws_route53_record" "target" {
  count   = var.route53_zone_id == null ? 0 : 1
  zone_id = data.aws_route53_zone.selected[0].zone_id
  name    = var.project_domain
  type    = "A"
  alias {
    name                   = aws_lb.api.dns_name
    zone_id                = aws_lb.api.zone_id
    evaluate_target_health = true
  }
  depends_on = [aws_route53_record.validation]
}
