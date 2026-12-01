# Aplica o Terraform no AWS Emulator com a conferência de conta. Uso (na raiz do repositório):
#   powershell -ExecutionPolicy Bypass -File platform/terraform/aws/apply-emulator.ps1 [-PlanOnly]
param([switch]$PlanOnly)
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '../../..')
try {
    . .\platform\aws-emulator\env-windows.ps1 | Out-Null
    $account = aws sts get-caller-identity --query Account --output text
    if ($account -ne '000000000000') { throw "Conta $account não é a do emulador. Interrompido." }
    Set-Location platform/terraform/aws
    terraform init -input=false
    if ($LASTEXITCODE -ne 0) { throw 'terraform init falhou.' }
    terraform plan -input=false -out=tfplan
    if ($LASTEXITCODE -ne 0) { throw 'terraform plan falhou.' }
    if (-not $PlanOnly) {
        terraform apply -input=false tfplan
        if ($LASTEXITCODE -ne 0) { throw 'terraform apply falhou. Veja o README (seção "O que o emulador ensinou").' }
    }
} finally { Pop-Location }
