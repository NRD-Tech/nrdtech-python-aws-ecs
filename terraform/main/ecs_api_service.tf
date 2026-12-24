# API service trigger (ALB + ECS service) - active when trigger_type is:
#   ecs_api_service          - public ALB (internet-facing)
#   ecs_internal_api_service - internal ALB, reachable only from inside the VPC (service-to-service)
# Set API_DOMAIN and API_ROOT_DOMAIN in config.<env> when using a custom domain + HTTPS.

locals {
  ecs_api_service_enabled = contains(["ecs_api_service", "ecs_service", "ecs_internal_api_service"], var.trigger_type)
  api_internal            = var.trigger_type == "ecs_internal_api_service"

  # Internal mode places the ALB and tasks in private subnets; public mode uses public
  # subnets. Both fall back to all VPC subnets when none match (see main.tf locals).
  api_private_subnets_exist = length(data.aws_subnets.private.ids) > 0
  api_subnets               = local.api_internal ? local.private_subnets_or_all : local.public_subnets_or_all

  # An explicit API_ALLOWED_CIDRS allowlist always wins. Otherwise internal APIs admit only
  # the VPC, and public APIs admit the internet - which is the point of that trigger, and is
  # now the single ingress path since tasks no longer accept traffic directly.
  api_alb_default_cidrs = local.api_internal ? [local.vpc_cidr] : ["0.0.0.0/0"]
  api_alb_ingress_cidrs = length(var.API_ALLOWED_CIDRS) > 0 ? var.API_ALLOWED_CIDRS : local.api_alb_default_cidrs

  # Public internet-facing ALBs bill ~$3.60/mo per AZ for public IPv4, and staging rarely
  # needs 3–4 AZ HA, so non-prod public ALBs are limited to 2 AZs. Only Fargate qualifies:
  # an ALB cannot reach a target in an AZ it does not serve, and this module places Fargate
  # tasks itself (api_task_subnets) whereas EC2 container instances may sit in any AZ.
  api_fargate = contains(["FARGATE", "FARGATE_SPOT"], var.LAUNCH_TYPE)
  api_trim_alb_azs = (
    local.api_fargate
    && !local.api_internal
    && !contains(["prod", "production"], var.ENVIRONMENT)
    && length(local.api_subnet_by_az) > 2
  )

  # One subnet per AZ so the trim below can never pick two subnets in the same AZ.
  api_subnet_az = { for id, subnet in data.aws_subnet.api : id => subnet.availability_zone }
  api_subnet_by_az = {
    for az in distinct(values(local.api_subnet_az)) :
    az => sort([for id, subnet_az in local.api_subnet_az : id if subnet_az == az])[0]
  }
  # min(): the map is empty when no API trigger is active, and slice() fails past the end.
  api_two_az_subnets = [
    for az in slice(sort(keys(local.api_subnet_by_az)), 0, min(2, length(local.api_subnet_by_az))) :
    local.api_subnet_by_az[az]
  ]

  alb_subnet_ids = local.api_trim_alb_azs ? local.api_two_az_subnets : local.api_subnets

  # Tasks run in the ALB's subnets so the two sets cannot drift apart: a task placed in an
  # AZ the ALB does not serve stays "unused" in the target group and the ALB returns 503.
  api_task_subnets = local.alb_subnet_ids

  api_fargate_strategy = tolist([{ capacity_provider = "FARGATE", weight = 1 }])
  api_fargate_spot_strategy = tolist([
    { capacity_provider = "FARGATE", weight = 2 },
    { capacity_provider = "FARGATE_SPOT", weight = 8 },
  ])
  api_ec2_strategy = tolist([{ capacity_provider = "EC2", weight = 1 }])

  api_ecs_target = local.ecs_api_service_enabled ? {
    capacity_provider_strategy = (
      var.LAUNCH_TYPE == "FARGATE" ? local.api_fargate_strategy :
      var.LAUNCH_TYPE == "FARGATE_SPOT" ? local.api_fargate_spot_strategy :
      local.api_ec2_strategy
    )
    network_configuration = (
      var.LAUNCH_TYPE == "FARGATE" || var.LAUNCH_TYPE == "FARGATE_SPOT"
        ? {
            security_groups  = [aws_security_group.ecs_sg[0].id]
            subnets          = local.api_task_subnets
            # Tasks in subnets without a NAT path still need a public IP to pull from ECR.
            assign_public_ip = local.api_internal ? !local.api_private_subnets_exist : true
          }
        : {
            security_groups  = [aws_security_group.ecs_sg[0].id]
            subnets          = local.api_task_subnets
            assign_public_ip = false
          }
    )
  } : null
}

locals {
  api_cluster_name = local.ecs_api_service_enabled ? element(split("/", aws_ecs_cluster.ecs.arn), 1) : ""
}

# aws_subnets only returns ids; the AZ of each candidate subnet is needed to keep the ALB
# and the tasks in the same AZs.
data "aws_subnet" "api" {
  for_each = local.ecs_api_service_enabled ? toset(local.api_subnets) : toset([])

  id = each.value
}

data "aws_route53_zone" "api_domain" {
  count = local.ecs_api_service_enabled && var.API_ROOT_DOMAIN != "" ? 1 : 0

  name = "${var.API_ROOT_DOMAIN}."
}

# Security groups first (referenced by api_ecs_target local and ALB).
#
# The task and ALB groups reference each other, so their rules live in standalone rule
# resources rather than inline blocks - inline blocks would form a dependency cycle, and
# the provider does not allow mixing inline rules with standalone ones on one group.
resource "aws_security_group" "ecs_sg" {
  count = local.ecs_api_service_enabled ? 1 : 0

  name   = "${var.APP_IDENT}-ecs-sg"
  vpc_id = local.vpc_id
}

# The ALB is the only way in, for both public and internal APIs. Public-mode tasks run in
# public subnets with a public IP (needed to reach ECR), so opening 8080 to the world here
# let anyone hit a task directly over plaintext HTTP and skip the ALB entirely - along with
# its TLS termination, access logs, and any WAF attached to it.
resource "aws_vpc_security_group_ingress_rule" "ecs_from_alb" {
  count = local.ecs_api_service_enabled ? 1 : 0

  security_group_id            = aws_security_group.ecs_sg[0].id
  referenced_security_group_id = aws_security_group.alb_sg[0].id
  from_port                    = 8080
  to_port                      = 8080
  ip_protocol                  = "tcp"
  description                  = "App port, from the ALB only"
}

resource "aws_vpc_security_group_egress_rule" "ecs_egress" {
  for_each = local.ecs_api_service_enabled ? local.task_egress_rule_map : {}

  security_group_id = aws_security_group.ecs_sg[0].id
  cidr_ipv4         = each.value.cidr_ipv4
  from_port         = each.value.from_port
  to_port           = each.value.to_port
  ip_protocol       = each.value.ip_protocol
  description       = each.value.description
}

resource "aws_security_group" "alb_sg" {
  count = local.ecs_api_service_enabled ? 1 : 0

  name   = "${var.APP_IDENT}-alb-sg"
  vpc_id = local.vpc_id
}

resource "aws_vpc_security_group_ingress_rule" "alb_http" {
  for_each = local.ecs_api_service_enabled ? toset(local.api_alb_ingress_cidrs) : toset([])

  security_group_id = aws_security_group.alb_sg[0].id
  cidr_ipv4         = each.value
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
  description       = "HTTP from allowed clients"
}

resource "aws_vpc_security_group_ingress_rule" "alb_https" {
  for_each = local.ecs_api_service_enabled ? toset(local.api_alb_ingress_cidrs) : toset([])

  security_group_id = aws_security_group.alb_sg[0].id
  cidr_ipv4         = each.value
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  description       = "HTTPS from allowed clients"
}

# The ALB only ever forwards to the target group, so it needs no other outbound reach.
resource "aws_vpc_security_group_egress_rule" "alb_to_tasks" {
  count = local.ecs_api_service_enabled ? 1 : 0

  security_group_id            = aws_security_group.alb_sg[0].id
  referenced_security_group_id = aws_security_group.ecs_sg[0].id
  from_port                    = 8080
  to_port                      = 8080
  ip_protocol                  = "tcp"
  description                  = "Forward to ECS tasks"
}

resource "aws_lb" "ecs_alb" {
  count = local.ecs_api_service_enabled ? 1 : 0

  name               = "${var.APP_IDENT}-alb"
  internal           = local.api_internal
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb_sg[0].id]
  subnets            = local.alb_subnet_ids

  enable_deletion_protection = false
  enable_http2               = true
  drop_invalid_header_fields = true
  idle_timeout               = 60
}

resource "aws_lb_target_group" "ecs_target_group" {
  count = local.ecs_api_service_enabled ? 1 : 0

  name        = "${var.APP_IDENT}-tg"
  port        = 8080
  protocol    = "HTTP"
  vpc_id      = local.vpc_id
  target_type = "ip"

  deregistration_delay = 30

  health_check {
    path                = "/healthcheck"
    healthy_threshold   = 2
    unhealthy_threshold = 2
    timeout             = 5
    interval            = 10
    matcher             = "200"
    port                = "traffic-port"
    protocol            = "HTTP"
  }
}

resource "aws_ecs_service" "ecs_service" {
  count = local.ecs_api_service_enabled ? 1 : 0

  depends_on = [aws_ecs_cluster_capacity_providers.fargate]

  name            = "${var.APP_IDENT}-service"
  cluster         = aws_ecs_cluster.ecs.arn
  task_definition = aws_ecs_task_definition.task_definition.arn
  desired_count   = var.MIN_COUNT
  deployment_maximum_percent         = 200
  deployment_minimum_healthy_percent = 100

  # Propagate service tags (Environment/Repository/Project) onto running tasks
  enable_ecs_managed_tags = true
  propagate_tags          = "SERVICE"

  dynamic "capacity_provider_strategy" {
    for_each = local.ecs_api_service_enabled ? local.api_ecs_target.capacity_provider_strategy : []
    content {
      capacity_provider = capacity_provider_strategy.value.capacity_provider
      weight            = capacity_provider_strategy.value.weight
    }
  }

  dynamic "network_configuration" {
    for_each = local.ecs_api_service_enabled ? [local.api_ecs_target.network_configuration] : []
    content {
      security_groups  = network_configuration.value.security_groups
      subnets          = network_configuration.value.subnets
      assign_public_ip = network_configuration.value.assign_public_ip
    }
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.ecs_target_group[0].arn
    container_name   = var.APP_IDENT
    container_port   = 8080
  }

  deployment_controller {
    type = "ECS"
  }

  lifecycle {
    create_before_destroy = true
    ignore_changes       = [desired_count]
  }
}

resource "aws_appautoscaling_target" "ecs_target" {
  count = local.ecs_api_service_enabled ? 1 : 0

  max_capacity       = var.MAX_COUNT
  min_capacity       = var.MIN_COUNT
  resource_id        = local.ecs_api_service_enabled ? "service/${local.api_cluster_name}/${aws_ecs_service.ecs_service[0].name}" : ""
  scalable_dimension  = "ecs:service:DesiredCount"
  service_namespace  = "ecs"
}

resource "aws_appautoscaling_policy" "scale_out" {
  count = local.ecs_api_service_enabled ? 1 : 0

  name                = "scale-out"
  service_namespace    = local.ecs_api_service_enabled ? aws_appautoscaling_target.ecs_target[0].service_namespace : "ecs"
  resource_id          = local.ecs_api_service_enabled ? aws_appautoscaling_target.ecs_target[0].resource_id : ""
  scalable_dimension   = local.ecs_api_service_enabled ? aws_appautoscaling_target.ecs_target[0].scalable_dimension : "ecs:service:DesiredCount"
  policy_type          = "TargetTrackingScaling"

  target_tracking_scaling_policy_configuration {
    target_value = 75.0
    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
    scale_out_cooldown = 60
    scale_in_cooldown  = 60
  }
}

resource "aws_lb_listener" "http_listener" {
  count = local.ecs_api_service_enabled ? 1 : 0

  load_balancer_arn = aws_lb.ecs_alb[0].arn
  port              = 80
  protocol          = "HTTP"

  # With a certificate, plain HTTP only redirects. Without API_DOMAIN there is no HTTPS
  # listener, so HTTP has to serve the app: use that for testing only.
  default_action {
    type             = var.API_DOMAIN != "" ? "redirect" : "forward"
    target_group_arn = var.API_DOMAIN != "" ? null : aws_lb_target_group.ecs_target_group[0].arn

    dynamic "redirect" {
      for_each = var.API_DOMAIN != "" ? [1] : []
      content {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }
}

# Certificate and HTTPS (only when API_DOMAIN is set).
# Certificate must be in the same region as the ALB (default provider); us-east-1 is only for CloudFront/API Gateway.
resource "aws_acm_certificate" "cert" {
  count = local.ecs_api_service_enabled && var.API_DOMAIN != "" ? 1 : 0

  domain_name       = var.API_DOMAIN
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cert_validation_records" {
  for_each = local.ecs_api_service_enabled && var.API_DOMAIN != "" ? {
    for dvo in aws_acm_certificate.cert[0].domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  } : {}

  zone_id = data.aws_route53_zone.api_domain[0].zone_id
  name    = each.value.name
  type    = each.value.type
  records = [each.value.record]
  ttl     = 60
}

resource "aws_acm_certificate_validation" "cert_validation" {
  count = local.ecs_api_service_enabled && var.API_DOMAIN != "" ? 1 : 0

  certificate_arn         = aws_acm_certificate.cert[0].arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation_records : r.fqdn]
}

resource "aws_lb_listener" "https_listener" {
  count = local.ecs_api_service_enabled && var.API_DOMAIN != "" ? 1 : 0

  depends_on         = [aws_acm_certificate_validation.cert_validation]
  load_balancer_arn  = aws_lb.ecs_alb[0].arn
  port               = 443
  protocol           = "HTTPS"
  # TLS 1.3 and 1.2 with forward-secret AEAD ciphers only, plus hybrid post-quantum
  # (ML-KEM) key exchange for clients that offer it. AWS's recommended policy.
  ssl_policy         = "ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09"
  certificate_arn    = aws_acm_certificate.cert[0].arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ecs_target_group[0].arn
  }
}

resource "aws_route53_record" "alb_dns_record" {
  count = local.ecs_api_service_enabled && var.API_DOMAIN != "" && var.API_ROOT_DOMAIN != "" ? 1 : 0

  zone_id = data.aws_route53_zone.api_domain[0].zone_id
  name    = var.API_DOMAIN
  type    = "A"

  alias {
    name                   = aws_lb.ecs_alb[0].dns_name
    zone_id                = aws_lb.ecs_alb[0].zone_id
    evaluate_target_health = true
  }
}
