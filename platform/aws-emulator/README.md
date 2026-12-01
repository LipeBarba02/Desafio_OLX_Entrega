# AWS Emulator — laboratório opcional, Windows + Docker

Referências oficiais:
- https://docs.aws.amazon.com/emulator/latest/userguide/getting-started.html
- https://docs.aws.amazon.com/emulator/latest/userguide/getting-started-docker.html
- https://docs.aws.amazon.com/emulator/latest/userguide/point-sdk-to-emulator.html

## Iniciar (PowerShell na raiz do repositório)

```powershell
powershell -ExecutionPolicy Bypass -File platform/aws-emulator/start-windows.ps1
```

O script usa o Dockerfile do tutorial oficial (arquitetura x86_64). Para computadores ARM, substituir a URL do RPM por `aws-emulator-aarch64.rpm`.

O emulador é exposto **somente em 127.0.0.1:9297**. O diretório `%USERPROFILE%\.aws\emulator` recebe credenciais e certificados temporários. Não o inclua no Git.

## Verificar (OUTRA janela PowerShell, na raiz do projeto)

```powershell
. .\platform\aws-emulator\env-windows.ps1
curl.exe --cacert "$env:USERPROFILE\.aws\emulator\9297\ca.pem" https://127.0.0.1:9297/__admin/health
aws sts get-caller-identity
```

Esperado: health `ok`; conta `000000000000`. **Se a conta não for 000000000000, pare: a CLI está apontando para a AWS real.**

As variáveis são locais à sessão. Evite rodar testes do emulador com credenciais reais configuradas.

## Java / Spring Boot (aula posterior)

O SDK Java 2.x precisa confiar no certificado local:
```powershell
$env:JAVA_TOOL_OPTIONS = "-Djavax.net.ssl.trustStore=$env:USERPROFILE\.aws\emulator\9297\truststore.p12 -Djavax.net.ssl.trustStoreType=PKCS12"
```

**Cuidado:** esse truststore substitui os certificados padrão da JVM e pode quebrar HTTPS para outros destinos. Na aula de integração criaremos uma configuração de confiança combinada e isolada. Não ativar globalmente nesta fundação.

O emulador não substitui EKS, RDS ou AWS real. Conferir suporte a cada API antes de criar exercícios. Estado emulado é volátil e se perde ao parar o processo.

## Provisionar o OLX Enterprise no laboratório

Pré-requisitos no Windows: Docker Desktop com Compose, Python 3.9+ com launcher `py`, AWS CLI v2 recente e o emulador do projeto. Execute na raiz. Se o emulador já está de pé com os arquivos gerados em `%USERPROFILE%\.aws\emulator\9297`, reutilize a instância. Para iniciar uma nova, use o iniciador acima em outro terminal.

```powershell
.\platform\aws-emulator\deploy-windows.ps1
```

O script espera quatro APIs com health UP. Provisiona primeiro em us-east-1 numa conta local verificada por STS. Para executar somente o provisionamento: `py -3 platform/aws-emulator/provision.py`. Cada chamada AWS força endpoint loopback, credenciais da instância e CA local. Aplique com um operador por vez. Reexecutar reutiliza repositórios e bucket e compara a última revisão ativa das tarefas. Se uma API retornar 501, registre serviço, operação e versão do emulador; o comando para nesse recurso. Depois de corrigir, execute de novo. Erros de senha, Flyway e dependências das aplicações aparecem em `docker compose logs`; preserve os volumes para diagnóstico.

| Recurso emulado | Estado que o script confere |
|---|---|
| ECR | Um repositório olx/<serviço> por backend, identificado por nome e URI |
| ECS | Quatro definições de tarefa, cada uma com URI ECR, tag lab, porta interna e variável PORT do processo |
| S3 | Bucket olx-enterprise-snapshots-local acessível; snapshot opcional conferido por leitura dos bytes |

As definições ECS descrevem os containers no plano de controle. A imagem executada vem do Dockerfile via Compose. Não há push das camadas ao ECR, tarefa em execução no ECS nem cluster EKS emulado. CPU 256 e memória 512 MiB nas definições são parâmetros de exemplo; não são recomendação de produção. Uma implantação AWS exigiria ainda rede, permissões de execução, imagens publicadas, secrets e dependências alcançáveis. A carga da consulta precisa ser medida separadamente.

Com o ID de um anúncio sintético já aprovado, execute:
```powershell
py -3 platform/aws-emulator/provision.py --snapshot $id
```
A ferramenta lê o estado do Ads Command no host, aceita só o ID solicitado em APPROVED, projeta cinco campos e escreve os bytes em S3. A chave contém adId e hash do conteúdo. Uma releitura divergente falha. Isto é um comprovante pontual de estado, não backup integral nem trilha imutável. Revogar a publicação não apaga automaticamente esse histórico. JSON local ou mocks não substituem a confirmação do endpoint.

Para parar apenas as aplicações: `docker compose --profile apps stop ads-service ads-query-service moderation-worker api-gateway`. O provisionador não apaga recursos. Emulador compartilhado deve ser preservado; numa instância descartável exclusiva, encerrar o processo descarta seu estado volátil. O rollback da extensão operacional consiste em interromper o exportador sob demanda; ele não participa do POST.
