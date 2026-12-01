# Este provider só fala com o AWS Emulator. Credenciais, CA e arquivo de config vêm do ambiente da sessão
# (platform/aws-emulator/env-windows.ps1): AWS_SHARED_CREDENTIALS_FILE, AWS_CONFIG_FILE e AWS_CA_BUNDLE.
# Nunca rode com credenciais reais carregadas. A checagem de conta abaixo interrompe o plan se não for o emulador.
provider "aws" {
  region                     = var.aws_region
  skip_metadata_api_check    = true
  skip_requesting_account_id = false
  s3_use_path_style          = true

  endpoints {
    sts            = var.emulator_endpoint
    iam            = var.emulator_endpoint
    ec2            = var.emulator_endpoint
    ecr            = var.emulator_endpoint
    ecs            = var.emulator_endpoint
    s3             = var.emulator_endpoint
    cloudwatchlogs = var.emulator_endpoint
    secretsmanager = var.emulator_endpoint
    rds            = var.emulator_endpoint
    elasticache    = var.emulator_endpoint
    kafka          = var.emulator_endpoint
    opensearch     = var.emulator_endpoint
    elbv2          = var.emulator_endpoint
  }
}

data "aws_caller_identity" "current" {
  lifecycle {
    postcondition {
      condition     = self.account_id == var.emulator_account_id
      error_message = "A conta não é a do emulador. Pare: o provider pode estar apontando para a AWS real."
    }
  }
}
