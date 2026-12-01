# Estado do trabalho: Kubernetes e AWS Emulator (01/12/2026)

Este arquivo é o ponto de retomada. Quem abrir uma conversa nova deve ler isto e o `README.md` de cada pasta citada.

## O que existe nesta branch (`feature/aws-emulator-provisioning`)
- `platform/aws-emulator/provision.py`, `test_provision.py`, `deploy-windows.ps1`: provisionamento por AWS CLI (ECR, ECS, S3 e snapshot de anúncio aprovado) com o papel de execução do ECS que o emulador exige. 5 testes offline passam.
- `platform/terraform/aws/`: a mesma arquitetura e mais RDS, ElastiCache, OpenSearch, MSK, VPC e balanceador, descrita em Terraform e aplicada no emulador. 41 recursos; o segundo `plan` respondeu "No changes". O README da pasta lista os quatro erros reais e as correções.
- `platform/kubernetes/olx-enterprise/`: manifests do OLX Enterprise completo no kind (PostgreSQL e Kafka com volume, dois Redis, OpenSearch, mock de moderação e os quatro serviços, com sondas, limites de memória e Secret para a senha do banco). Aplicados e funcionando em 30/11/2026.

## O que foi verificado e o que não foi
Verificado por execução: os 10 pods ficaram prontos; `POST /api/ads` pelo gateway devolveu 202; o anúncio chegou a `APPROVED` em cerca de 10 s; a linha da Outbox ficou `PUBLISHED`; o snapshot do anúncio aprovado foi gravado no S3 do emulador e conferido pelo hash; o Terraform criou e conferiu os recursos no emulador.
Não verificado: carga real, alta disponibilidade, os testes dos módulos `moderation-worker`, `ads-query-service` e `api-gateway`, e a instalação em AWS de verdade.

## Defeito conhecido no código (Ads Query)
A projeção para o OpenSearch falha para todo anúncio: o campo `createdAt` é enviado como número decimal e o índice o espera como data (`mapper_parsing_exception`). O evento passa por 5 tentativas e vai para a DLT; a busca fica vazia e o detalhe pelo gateway devolve 404. A causa provável é o `RestClient.builder()` padrão, sem o `ObjectMapper` do Spring Boot. Não foi corrigido. Decisão pendente: corrigir o código, ajustar o mapeamento do índice ou deixar como caso de estudo.

## Limites do emulador (medidos)
Aceita criar e consultar os recursos de plano de controle, mas nenhum container roda nele (`run-task` fica `PROVISIONING`). O estado é volátil. Telemetria: o emulador envia telemetria por padrão; desligue com `-e EMULATOR_TELEMETRY=off` no `docker run`.

## Como recriar do zero
1. Emulador: `platform/aws-emulator/start-windows.ps1` (ou `docker run -d --name olx-aws-emulator -e EMULATOR_TELEMETRY=off ...`, como no README da pasta).
2. AWS: `platform/terraform/aws/apply-emulator.ps1` (Terraform) ou `py -3 platform/aws-emulator/provision.py` (CLI). Escolha um.
3. Kubernetes: `platform/kubernetes/olx-enterprise/README.md`. Atenção: `kind load docker-image` falha em lote com imagens multiplataforma (postgres, kafka, redis, opensearch); carregue uma por vez e, se falhar, use `docker save --platform linux/amd64 IMAGEM | docker exec --privileged -i olx-local-control-plane ctr --namespace=k8s.io images import --digests --snapshotter=overlayfs -`.

## Pendências do curso
Revisor independente nas aulas 2.1 e 2.2; escrever as aulas de Kubernetes e do AWS Emulator no formato do curso; reconferir as contagens de testes com o 9º teste de validação; decidir sobre o defeito do Ads Query.
As evidências e os scripts de apoio estão em `C:\Users\User\Documents\olx_curso_src\evidencias_k8s_aws\` e `evidencias_aula02_docker\`.
