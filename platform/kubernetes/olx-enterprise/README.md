# OLX Enterprise no Kubernetes (kind) — laboratório

Estes manifests sobem no namespace `olx-enterprise` o mesmo conjunto que o `compose.yaml` sobe com o perfil `apps`:
PostgreSQL, Kafka, dois Redis, OpenSearch, o mock de moderação e os quatro serviços (Ads Command, Moderation Worker,
Ads Query e API Gateway). Não há `NodePort` nem `Ingress`: o acesso do host é por `kubectl port-forward`.

Ordem (PowerShell, na raiz do repositório):

```powershell
# 1. imagens locais com tag fixa e carga no no do kind (uma por vez)
docker tag olx-enterprise-ads-service:latest olx/ads-service:lab
docker tag olx-enterprise-moderation-worker:latest olx/moderation-worker:lab
docker tag olx-enterprise-ads-query-service:latest olx/ads-query-service:lab
docker tag olx-enterprise-api-gateway:latest olx/api-gateway:lab
docker tag olx-enterprise-moderation:latest olx/moderation-mock:lab
kind load docker-image olx/ads-service:lab --name olx-local   # repita para cada imagem, inclusive as de infraestrutura

# 2. namespace e Secret do banco (a senha nunca vai para um arquivo)
kubectl apply -f platform/kubernetes/olx-enterprise/00-namespace.yaml
kubectl create secret generic olx-db -n olx-enterprise --from-literal=password='<escolha uma senha de laboratorio>'

# 3. infraestrutura e espera
kubectl apply -f platform/kubernetes/olx-enterprise/10-postgres.yaml -f platform/kubernetes/olx-enterprise/20-kafka.yaml `
  -f platform/kubernetes/olx-enterprise/30-redis.yaml -f platform/kubernetes/olx-enterprise/40-opensearch.yaml `
  -f platform/kubernetes/olx-enterprise/50-moderation-mock.yaml
kubectl rollout status statefulset/postgres statefulset/kafka -n olx-enterprise

# 4. serviços
kubectl apply -f platform/kubernetes/olx-enterprise/60-shared-config.yaml
kubectl apply -f platform/kubernetes/olx-enterprise/61-ads-service.yaml -f platform/kubernetes/olx-enterprise/62-moderation-worker.yaml `
  -f platform/kubernetes/olx-enterprise/63-ads-query-service.yaml -f platform/kubernetes/olx-enterprise/64-api-gateway.yaml
kubectl rollout status deployment/ads-service -n olx-enterprise

# 5. acesso do host
kubectl port-forward -n olx-enterprise svc/api-gateway 8081:8081
```

Remover tudo (apaga também os volumes do namespace): `kubectl delete namespace olx-enterprise`.
Os dois demos que já existem no namespace `default` do cluster não são tocados por nada aqui.
