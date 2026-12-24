resource "aws_cloudwatch_log_group" "log_group" {
  name              = "/ecs/${var.APP_IDENT}"
  retention_in_days = var.LOG_RETENTION_DAYS
}
