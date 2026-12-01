variable "aws_region" {
  description = "Região usada no emulador"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefixo dos recursos do laboratório"
  type        = string
  default     = "olx-enterprise-lab"
}

variable "emulator_endpoint" {
  description = "Endpoint HTTPS do AWS Emulator (somente loopback)"
  type        = string
  default     = "https://127.0.0.1:9297"
}

variable "emulator_account_id" {
  description = "Conta que o emulador devolve no STS. Qualquer outra conta interrompe o plan."
  type        = string
  default     = "000000000000"
}

variable "image_tag" {
  description = "Tag das imagens (a mesma usada no kind e no provision.py)"
  type        = string
  default     = "lab"
}
