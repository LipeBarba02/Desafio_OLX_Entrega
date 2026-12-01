# Dados: o que o compose.yaml sobe como postgres, kafka, redis-quota, redis-cache e opensearch.
resource "aws_db_subnet_group" "main" {
  name       = "${var.project_name}-db"
  subnet_ids = [for s in aws_subnet.private : s.id]
  tags       = local.tags
}

resource "aws_db_instance" "postgres" {
  identifier              = "olx-postgres"
  engine                  = "postgres"
  engine_version          = "16"
  instance_class          = "db.t4g.micro"
  allocated_storage       = 20
  db_name                 = "ads"
  username                = "olx"
  password                = random_password.db.result
  db_subnet_group_name    = aws_db_subnet_group.main.name
  vpc_security_group_ids  = [aws_security_group.app.id]
  publicly_accessible     = false
  backup_retention_period = 0
  skip_final_snapshot     = true
  tags                    = local.tags

  timeouts {
    create = "5m"
    delete = "5m"
  }
}

resource "aws_elasticache_subnet_group" "main" {
  name       = "${var.project_name}-redis"
  subnet_ids = [for s in aws_subnet.private : s.id]
}

# Cota do moderador: não pode perder ficha (ADR-012). Em ElastiCache a política é um parâmetro.
resource "aws_elasticache_parameter_group" "quota" {
  name   = "olx-redis-quota"
  family = "redis7"
  parameter {
    name  = "maxmemory-policy"
    value = "noeviction"
  }
}

# Cache de detalhe: pode descartar a chave menos usada.
resource "aws_elasticache_parameter_group" "cache" {
  name   = "olx-redis-cache"
  family = "redis7"
  parameter {
    name  = "maxmemory-policy"
    value = "allkeys-lru"
  }
}

resource "aws_elasticache_cluster" "quota" {
  cluster_id           = "olx-redis-quota"
  engine               = "redis"
  node_type            = "cache.t4g.micro"
  num_cache_nodes      = 1
  parameter_group_name = aws_elasticache_parameter_group.quota.name
  subnet_group_name    = aws_elasticache_subnet_group.main.name
  security_group_ids   = [aws_security_group.app.id]
  tags                 = local.tags

  timeouts {
    create = "5m"
    delete = "5m"
  }
}

resource "aws_elasticache_cluster" "cache" {
  cluster_id           = "olx-redis-cache"
  engine               = "redis"
  node_type            = "cache.t4g.micro"
  num_cache_nodes      = 1
  parameter_group_name = aws_elasticache_parameter_group.cache.name
  subnet_group_name    = aws_elasticache_subnet_group.main.name
  security_group_ids   = [aws_security_group.app.id]
  tags                 = local.tags

  timeouts {
    create = "5m"
    delete = "5m"
  }
}
