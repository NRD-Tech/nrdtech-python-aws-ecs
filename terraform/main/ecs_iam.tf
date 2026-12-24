################# EXECUTION ROLE

# IAM Role for ECS Task Execution
resource "aws_iam_role" "ecs_task_execution_role" {
  name = "ecs_task_execution_role_${var.APP_IDENT}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task_execution_role_policy" {
  role       = aws_iam_role.ecs_task_execution_role.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

################# TASK ROLE

resource "aws_iam_role" "ecs_task_role" {
  name = "ecs_task_role_${var.APP_IDENT}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17",
    Statement = [
      {
        Effect    = "Allow",
        Principal = { Service = "ecs-tasks.amazonaws.com" },
        Action    = "sts:AssumeRole"
      }
    ]
  })
}

# What the application code itself may do. Secrets are limited to this app's own prefix, and
# there is no S3 access until buckets are named. Container logs use the execution role above.
resource "aws_iam_policy" "ecs_task_policy" {
  name = "ecs_task_policy_${var.APP_IDENT}"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Effect = "Allow"
          Action = ["secretsmanager:GetSecretValue"]
          Resource = concat(
            ["arn:aws:secretsmanager:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:secret:${var.APP_IDENT}/*"],
            var.TASK_SECRET_ARNS
          )
        }
      ],
      length(var.TASK_S3_BUCKETS) == 0 ? [] : [
        {
          Effect   = "Allow"
          Action   = ["s3:ListBucket"]
          Resource = [for b in var.TASK_S3_BUCKETS : "arn:aws:s3:::${b}"]
        },
        {
          Effect   = "Allow"
          Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
          Resource = [for b in var.TASK_S3_BUCKETS : "arn:aws:s3:::${b}/*"]
        }
      ]
    )
  })
}

resource "aws_iam_role_policy_attachment" "ecs_task_policy" {
  role       = aws_iam_role.ecs_task_role.name
  policy_arn = aws_iam_policy.ecs_task_policy.arn
}
