resource "aws_ecr_repository" "service" {
  for_each = local.services
  name     = "olx/${each.key}"
  tags     = local.tags
}

# O ECS exige papel de execução em tarefa Fargate com imagem do ECR (erro real visto no emulador).
resource "aws_iam_role" "task_execution" {
  name = "olx-ecs-task-execution"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
  tags = local.tags
}

resource "aws_iam_role_policy_attachment" "task_execution" {
  role       = aws_iam_role.task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_cloudwatch_log_group" "service" {
  for_each          = local.services
  name              = "/olx/${each.key}"
  retention_in_days = 7
  tags              = local.tags
}

resource "aws_ecs_cluster" "main" {
  name = "olx-enterprise"
  tags = local.tags
}

resource "aws_ecs_task_definition" "service" {
  for_each                 = local.services
  family                   = "olx-${each.key}"
  cpu                      = "256"
  memory                   = "512"
  network_mode             = "awsvpc"
  requires_compatibilities = ["FARGATE"]
  execution_role_arn       = aws_iam_role.task_execution.arn

  container_definitions = jsonencode([{
    name         = each.key
    image        = "${aws_ecr_repository.service[each.key].repository_url}:${var.image_tag}"
    essential    = true
    environment  = [{ name = "PORT", value = tostring(each.value) }]
    portMappings = [{ containerPort = each.value, protocol = "tcp" }]
  }])

  tags = local.tags
}
