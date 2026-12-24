resource "aws_ecs_cluster" "ecs" {
  name = var.APP_IDENT
}

# Services pick FARGATE / FARGATE_SPOT through a capacity provider strategy, which only works
# for providers associated with the cluster.
resource "aws_ecs_cluster_capacity_providers" "fargate" {
  count = var.LAUNCH_TYPE == "EC2" ? 0 : 1

  cluster_name       = aws_ecs_cluster.ecs.name
  capacity_providers = ["FARGATE", "FARGATE_SPOT"]
}
