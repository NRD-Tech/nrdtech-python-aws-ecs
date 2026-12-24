# ECS Service failure alarm (optional; only when an API service trigger is active and ENVIRONMENT = prod)
# Set ALERT_EMAIL to receive it.

# Alarm text only, nothing sensitive. The free AWS-managed key (alias/aws/sns) must not be used
# here: CloudWatch cannot publish through it, so alarms would silently stop arriving.
#trivy:ignore:AWS-0095
resource "aws_sns_topic" "ecs_alerts" {
  count = local.ecs_api_service_enabled && var.ENVIRONMENT == "prod" ? 1 : 0

  name = "${var.APP_IDENT}-alerts"
}

# Fires when the load balancer sees unhealthy tasks for 3 minutes in a row.
resource "aws_cloudwatch_metric_alarm" "ecs_failure_alarm" {
  count = local.ecs_api_service_enabled && var.ENVIRONMENT == "prod" ? 1 : 0

  alarm_name          = "${var.APP_IDENT}-ecs-failure-alarm"
  alarm_description   = "Alarm when ${var.APP_IDENT} has unhealthy ECS tasks behind the ALB"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 3
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  alarm_actions       = [aws_sns_topic.ecs_alerts[0].arn]
  treat_missing_data  = "notBreaching"

  dimensions = {
    TargetGroup  = aws_lb_target_group.ecs_target_group[0].arn_suffix
    LoadBalancer = aws_lb.ecs_alb[0].arn_suffix
  }
}

resource "aws_sns_topic_subscription" "ecs_alerts_email" {
  count = local.ecs_api_service_enabled && var.ENVIRONMENT == "prod" && var.ALERT_EMAIL != "" ? 1 : 0

  topic_arn = aws_sns_topic.ecs_alerts[0].arn
  protocol  = "email"
  endpoint  = var.ALERT_EMAIL
}
