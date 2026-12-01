$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '../..')
try {
    py -3 platform/aws-emulator/provision.py
    if ($LASTEXITCODE -ne 0) { throw 'Provisionamento interrompido. Veja o recurso indicado acima.' }
    docker compose --profile apps up -d --build ads-service moderation-worker ads-query-service api-gateway
    if ($LASTEXITCODE -ne 0) { throw 'Falha ao subir os serviços Enterprise.' }
    $port = if ($env:ADS_HOST_PORT) { $env:ADS_HOST_PORT } else { '8082' }
    foreach ($p in @($port,'8084','8086','8081')) {
        $ready = $false
        for ($i=0; $i -lt 30; $i++) {
            try {
                $r = Invoke-RestMethod "http://127.0.0.1:$p/actuator/health" -TimeoutSec 3
                if ($r.status -eq 'UP') { $ready=$true; break }
            } catch {}
            Start-Sleep -Seconds 2
        }
        if (!$ready) { throw "Sem health UP na porta $p. Consulte docker compose logs." }
        Write-Host "UP $p"
    }
} finally { Pop-Location }
