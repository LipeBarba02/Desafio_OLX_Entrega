# Fundação do OLX Enterprise descrita como infraestrutura AWS, aplicada somente no AWS Emulator.
# O emulador modela o plano de controle: os recursos existem para a API, mas nenhum container roda nele.
# A execução real continua no Docker/kind (platform/kubernetes/olx-enterprise).
locals {
  tags = {
    Project     = var.project_name
    Environment = "learning"
    ManagedBy   = "terraform"
  }

  # porta de cada serviço, as mesmas do compose.yaml e do provision.py
  services = {
    "ads-service"       = 8082
    "moderation-worker" = 8084
    "ads-query-service" = 8086
    "api-gateway"       = 8081
  }
}

# Senha de laboratório gerada pelo Terraform. Fica no estado local (terraform.tfstate): não versionar.
resource "random_password" "db" {
  length  = 24
  special = false
}

resource "aws_secretsmanager_secret" "db" {
  name = "olx/db-password"
  tags = local.tags
}

resource "aws_secretsmanager_secret_version" "db" {
  secret_id     = aws_secretsmanager_secret.db.id
  secret_string = random_password.db.result
}

# Bucket dos snapshots de anúncios aprovados (usado por platform/aws-emulator/provision.py --snapshot)
resource "aws_s3_bucket" "snapshots" {
  bucket = "olx-enterprise-snapshots-local"
  tags   = local.tags
}
