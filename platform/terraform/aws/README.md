# Terraform no AWS Emulator

Descreve a arquitetura do OLX Enterprise como infraestrutura AWS e a aplica **somente no AWS Emulator** (`https://127.0.0.1:9297`). O emulador modela o plano de controle: os recursos existem para a API, mas nenhum container roda nele. A execução real fica no kind (`platform/kubernetes/olx-enterprise`) ou no Compose.

## O que é criado (41 recursos, verificado em 01/12/2026)
- Segurança: senha de laboratório gerada pelo Terraform (`random_password`) guardada em um segredo `olx/db-password` no Secrets Manager.
- Armazenamento: bucket `olx-enterprise-snapshots-local` (usado por `platform/aws-emulator/provision.py --snapshot`).
- Rede: VPC `10.20.0.0/16`, duas sub-redes, grupo de segurança, gateway de internet e tabela de rotas.
- Contêineres: 4 repositórios ECR `olx/<serviço>`, papel IAM de execução do ECS, 4 grupos de log, cluster ECS `olx-enterprise`, 4 definições de tarefa Fargate e um serviço ECS para o `api-gateway`.
- Dados: RDS PostgreSQL 16, dois ElastiCache Redis (cota com `noeviction`, cache com `allkeys-lru`), domínio OpenSearch 2.19 e cluster MSK (Kafka).
- Borda: Application Load Balancer na porta 80 apontando para o `api-gateway` (8081).

## Como rodar (PowerShell, na raiz do repositório)
Pré-requisitos: emulador de pé (`platform/aws-emulator/start-windows.ps1`), AWS CLI v2 e Terraform 1.8 ou mais novo (testado com 1.17.2).
```powershell
. .\platform\aws-emulator\env-windows.ps1        # aponta a CLI e o Terraform para o emulador
aws sts get-caller-identity                       # deve devolver a conta 000000000000; se não, PARE
cd platform\terraform\aws
terraform init
terraform plan
terraform apply
```
Um `terraform plan` seguinte deve responder "No changes". O provider confere a conta (`data.aws_caller_identity` com `postcondition`): em qualquer conta diferente de `000000000000` o plan falha.

## O que o emulador ensinou (erros reais, em ordem)
1. **Papel de execução do ECS.** Tarefa Fargate com imagem do ECR exige `execution_role_arn`; sem ele o emulador responde `ClientException`. O mesmo vale para o `provision.py`, que foi corrigido.
2. **Balanceador exige gateway de internet.** `CreateLoadBalancer` falhou com `InvalidSubnet: VPC has no internet gateway`. A regra é da AWS real e o emulador a aplica; por isso existem `aws_internet_gateway`, a tabela de rotas e as associações.
3. **Domínio OpenSearch derrubou o provider.** Na primeira criação o plugin respondeu "Plugin did not respond" e o estado local não guardou o domínio, que já existia no emulador. A recuperação foi `terraform import aws_opensearch_domain.ads olx-ads`. Se acontecer de novo, faça o mesmo.
4. **MSK mostrava diferença permanente.** O emulador devolve `client_broker = TLS_PLAINTEXT` e ignora o valor pedido. Por isso o recurso tem `ignore_changes = [encryption_info]`. Na AWS real, remova essa linha e mantenha TLS.
5. **Tempos:** ElastiCache cerca de 30 s, RDS cerca de 1 min 22 s; os demais respondem em segundos.

## Limites e cuidados
- Nenhum container das aplicações roda no emulador. `run-task` só cria um registro `PROVISIONING`.
- O estado do emulador é volátil: ao reiniciá-lo, os recursos somem e o `terraform.tfstate` local fica defasado. Apague `terraform.tfstate*` antes de aplicar de novo.
- `terraform.tfstate` contém a senha gerada: está no `.gitignore` e não deve ser versionado. Versione `.terraform.lock.hcl`.
- `provision.py` e Terraform criam os mesmos nomes (papel, ECR, bucket, definições). Use um dos dois por vez; não verifiquei os dois em sequência.
- Estas contas de capacidade e tipos de instância são de laboratório, não recomendação de produção. Na AWS real faltariam NAT, sub-redes públicas e privadas separadas, segredos fora do estado, backend remoto do estado e estimativa de custo.
- Nunca rode estes comandos com credenciais reais carregadas.
