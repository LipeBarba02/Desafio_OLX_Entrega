# Fluxos, classes e métodos

Guia de leitura do código, por fluxo. Cada fluxo tem um diagrama (Mermaid, renderizado pelo GitHub) e a lista das classes e métodos que ele toca, com o que cada método faz. Descreve o código como está no repositório.

Índice
1. Visão geral e portas de entrada
2. Solução simples: cadastro síncrono
3. Enterprise: cadastro (POST) e Outbox
4. Enterprise: relay da Outbox para o Kafka
5. Enterprise: moderação e cota global no Redis
6. Enterprise: aplicação da decisão no ads-service
7. Enterprise: projeção no OpenSearch
8. Enterprise: busca
9. Enterprise: detalhe com cache
10. Retry e DLT (vale para os três consumidores)
11. Mapa de classes por serviço

---
## 1. Visão geral e portas de entrada

```mermaid
flowchart LR
    U[Cliente] --> G[api-gateway]
    G -- "POST /api/ads" --> A[ads-service]
    G -- "GET /api/ads, /api/ads/search, /api/ads/{id}" --> Q[ads-query-service]
    A -- "grava anúncio + outbox" --> PG[(PostgreSQL)]
    A -- "relay publica ads.submitted.v1" --> K{{Kafka}}
    K --> W[moderation-worker]
    W -- "cota" --> RQ[(Redis quota)]
    W -- "POST /v1/moderation/check" --> M[mock moderador]
    W -- "ads.moderation-decided.v1" --> K
    K --> A
    K --> Q
    Q -- "projeção" --> OS[(OpenSearch)]
    Q -- "cache" --> RC[(Redis cache)]
    Q -- "detalhe no miss" --> A
```

Rotas do gateway (`api-gateway`, configuração de rotas):
- `POST /api/ads/**` vai para o `ads-service` (remove o prefixo `/api`).
- `GET /api/ads` e `GET /api/ads/` vão para `/ads/search` do `ads-query-service`.
- `GET /api/ads/search/**` e `GET /api/search/**` vão para `/ads/search` do `ads-query-service`.
- `GET /api/ads/{id}` vai para `/ads/{id}` do `ads-query-service`.
- `GET /api/query/ads/**` vai para o `ads-query-service` (remove dois segmentos).

### Dois eixos, dois desenhos
- Escrita (cadastro e moderação, seções 3 a 6): o gargalo é o limite de 5 requisições por segundo do moderador externo. Por isso há fila (Kafka), Outbox e cota global no Redis. O problema é vazão limitada por um terceiro.
- Leitura (busca e detalhe, seções 7 a 9): o moderador não limita nada. O problema é o volume acumulado, porque os anúncios aprovados só crescem, e a latência da busca e da compra. Por isso há uma projeção de leitura no OpenSearch (índice invertido, filtro, paginação por cursor) e um cache Redis no detalhe, em um serviço separado que escala independente da escrita.
- Custo da separação: consistência eventual (o índice atrasa em relação à decisão) e mais peças para operar. Redis e OpenSearch só se justificam se medição mostrar ganho (ADR-007); este repositório não traz teste de carga.

---
## 2. Solução simples: cadastro síncrono (`solutions/simple`)

```mermaid
sequenceDiagram
    participant C as Cliente
    participant AC as AdController
    participant AS as AdService
    participant MC as ModerationClient
    participant M as Mock moderador
    participant R as AdRepository
    participant DB as PostgreSQL
    C->>AC: POST /ads (JSON)
    AC->>AC: @Valid valida a borda (400 se inválido)
    AC->>AS: create(request)
    AS->>AS: parsedCategory, requireDatabasePrice, normalizedImages
    AS->>MC: check(title, description, price, category)
    MC->>M: POST /v1/moderation/check
    M-->>MC: approved ou rejected
    MC-->>AS: Decision
    AS->>R: save(AdEntity) em transação curta
    R->>DB: INSERT
    AS-->>AC: AdResponse
    AC-->>C: 201 Created + Location
```

Classes e métodos:
- `AdController` (web):
  - `create(request)`: recebe o JSON validado e devolve 201 com o cabeçalho `Location`.
  - `list(category, page, size)` e `get(id)`: delegam à leitura do `AdService`.
- `AdService` (application):
  - `create(request)`: converte a categoria, confere o preço, normaliza as imagens, chama o moderador ANTES de abrir a transação e só então grava com o status decidido.
  - `requireDatabasePrice(price)`: recusa preço que não cabe em NUMERIC(19,2) (escala maior que 2 ou mais de 17 dígitos inteiros).
  - `save(...)`: cria o `AdEntity` com `UUID` novo e o horário do `Clock` e chama `repository.save`.
  - `list(categoryCode, page, size)`: só anúncios APPROVED, ordenados por `createdAt` decrescente, tamanho limitado a 100.
  - `get(id)`: busca por id; se não existe, lança `AdNotFoundException`.
- `ModerationClient` (moderation):
  - `check(title, description, price, category)`: chama o mock por HTTP com timeouts de conexão e leitura; resposta vazia vira `ModerationUnavailableException`; aceita o motivo em `reason` ou `rejection_reason`.
- `ApiExceptionHandler`: `IllegalArgumentException` e erro de validação viram 400; `AdNotFoundException` vira 404; falha do moderador vira 502.

---
## 3. Enterprise: cadastro (POST) e Outbox (`ads-service`)

```mermaid
sequenceDiagram
    participant C as Cliente
    participant G as api-gateway
    participant AC as AdController
    participant CR as CreateAdRequest
    participant AD as AdDraft
    participant S as AdSubmissionService
    participant DB as PostgreSQL
    C->>G: POST /api/ads
    G->>AC: POST /ads
    AC->>AC: @Valid (400 se inválido)
    AC->>CR: toDraft()
    CR->>AD: new AdDraft(...) valida invariantes de domínio
    AC->>S: submit(draft)
    Note over S,DB: uma transação só no PostgreSQL
    S->>DB: INSERT ads (status PENDING_MODERATION) + ad_images
    S->>DB: INSERT outbox_events (PENDING, payload JSON do AdSubmittedV1)
    S-->>AC: AdSubmissionResult(adId, status)
    AC-->>C: 202 Accepted + Location /ads/id
```

Classes e métodos:
- `AdController` (web):
  - `create(request)`: transforma o request em `AdDraft`, chama `submit` e devolve 202 com `Location` e o corpo `AdCreatedResponse(adId, status)`. O moderador NÃO é chamado aqui.
  - `list(category, page, size)` e `get(id)`: leitura direta do banco do `ads-service` (também alimenta o detalhe do serviço de consulta).
- `CreateAdRequest` (record):
  - anotações de borda: título 10 a 100, descrição não vazia, preço positivo, categoria não vazia, imagens não vazias.
  - `toDraft()`: converte a categoria com `Category.fromCode(category.strip())` e cria o `AdDraft`.
- `AdDraft` (record, domínio, sem Spring nem JPA):
  - construtor compacto: apara título e descrição, confere tamanho do título (10 a 100), preço positivo e que cabe em NUMERIC(19,2), e normaliza as imagens.
  - `requiredText(value, field)`: recusa nulo ou vazio e devolve o texto aparado.
  - `normalizeImage(value)`: exige URL absoluta http ou https com host.
- `Category` (enum): `fromCode(code)` procura sem diferenciar maiúsculas e lança `IllegalArgumentException` se não existe; `code()` devolve o código em português (por exemplo `eletronicos`).
- `AdSubmissionService` (application):
  - `submit(draft)` (`@Transactional`): gera `adId` e `eventId`, grava o `AdEntity` PENDING_MODERATION e uma linha de Outbox PENDING com o JSON de `AdSubmittedV1`. Se a serialização falhar, a exceção desfaz a transação inteira.
  - `serialize(event)`: converte o evento em JSON com o `ObjectMapper`.
- `AdEntity` (persistence): construtor cria o anúncio com status PENDING_MODERATION; `applyModeration(status, reason)` aceita só APPROVED ou REJECTED, e guarda o motivo só quando REJECTED.
- `OutboxEventEntity` (persistence): `pending(...)` cria a linha com status PENDING; os estados são PENDING, IN_FLIGHT e PUBLISHED.
- `AdQueryService` (application): `list(category, page, size)` (somente APPROVED, tamanho máximo 100, transação só de leitura) e `get(id)`.

---
## 4. Enterprise: relay da Outbox para o Kafka (`OutboxRelay`)

```mermaid
sequenceDiagram
    participant R as OutboxRelay
    participant O as OutboxEventRepository
    participant DB as PostgreSQL
    participant K as Kafka ads.submitted.v1
    loop a cada 1 s (fixedDelay)
        R->>O: findEligible(now, 100)
        O->>DB: SELECT PENDING vencidos ou IN_FLIGHT com lease vencida
        loop cada candidato
            R->>O: claim(id, now, now+120s)
            O->>DB: UPDATE condicional para IN_FLIGHT, attempt_count + 1
            O-->>R: 1 (ganhou) ou 0 (outra instância ganhou)
        end
        R->>K: send(topic, chave adId, payload) para cada reservada
        K-->>R: confirmação (acks=all), espera até 35 s
        R->>O: markPublished(id)
        Note over R,O: se falhar ou estourar o tempo: scheduleRetry(id, próximo horário, erro)
    end
```

Classes e métodos:
- `OutboxRelay` (application, `@Component`):
  - `publishPendingEvents()` (`@Scheduled`, espera 1 s entre execuções): busca até 100 candidatas, reserva cada uma e publica as que reservou.
  - `publishBatch(claimed)`: inicia todos os envios assíncronos, depois espera a confirmação de todos (até 35 s) e marca cada um como PUBLISHED.
  - `scheduleRetry(event, failure)`: devolve a linha para PENDING com `next_attempt_at` calculado por espera exponencial (1, 2, 4... até 60 s) com sorteio, e guarda o erro (até 1000 caracteres).
- `OutboxEventRepository`:
  - `findEligible(now, pageable)`: PENDING com `next_attempt_at` vencido, ou IN_FLIGHT com lease vencida (recuperação de queda), em ordem de criação.
  - `claim(id, now, leaseUntil)`: UPDATE condicional para IN_FLIGHT. Devolve 1 para quem ganhou e 0 para quem perdeu: é a arbitragem entre instâncias.
  - `markPublished(id, publishedAt)`: IN_FLIGHT vira PUBLISHED, zera lease e erro.
  - `scheduleRetry(id, nextAttemptAt, lastError)`: IN_FLIGHT volta para PENDING com novo horário.
- Garantia: uma queda entre a confirmação do Kafka e `markPublished` publica a mesma linha duas vezes; o `eventId` é o mesmo, e os consumidores toleram.

---
## 5. Enterprise: moderação e cota global no Redis (`moderation-worker`)

```mermaid
sequenceDiagram
    participant K as Kafka ads.submitted.v1
    participant MC as ModerationConsumer
    participant DR as ModerationDecisionRepository
    participant Q as GlobalQuotaGate
    participant R as Redis quota
    participant H as ModerationHttpClient
    participant M as Mock moderador
    participant K2 as Kafka ads.moderation-decided.v1
    K->>MC: onAdSubmitted(payload)
    MC->>DR: findById(eventId)
    alt decisão já gravada
        MC->>MC: pula a chamada externa
    else primeira vez
        loop até haver ficha
            MC->>Q: acquire()
            Q->>R: script Lua (token bucket)
            R-->>Q: 1 (ficha) ou 0 (espera 75 ms)
        end
        MC->>H: check(ad)
        H->>M: POST /v1/moderation/check
        M-->>H: approved ou rejected (ou 429)
        MC->>DR: saveAndFlush(decisão com event_id como chave)
    end
    MC->>K2: send(chave adId, AdModerationDecidedV1) e espera até 15 s
    Note over MC,K: offset só é confirmado depois de tudo isso
```

Classes e métodos:
- `ModerationConsumer`:
  - `onAdSubmitted(payload)` (`@KafkaListener` grupo `moderation-worker`, `@RetryableTopic` 4 tentativas): lê o evento, reaproveita decisão já gravada, senão pega ficha, chama o moderador, grava a decisão e publica o resultado.
  - `waitForRetryAfter(failure)`: se o mock devolveu 429 com `Retry-After`, espera esse tempo (máximo 30 s) antes de relançar o erro.
  - `storeDecision(ad, response)`: grava a decisão com `event_id` como chave; se outra entrega gravou antes (violação de unicidade), lê a existente.
  - `onDeadLetter(payload)` (`@DltHandler`): registra o `eventId` (sem o corpo, que pode ter dado do usuário).
- `GlobalQuotaGate`:
  - `acquire()`: repete o script a cada 75 ms até receber uma ficha; é fail-closed (se o Redis falhar, a exceção sobe e o evento vai para o retry).
  - script Lua `TOKEN_BUCKET_LUA`: usa o relógio do Redis (`TIME`), repõe fichas pelo tempo decorrido (4 por segundo, teto 4), gasta 1 se houver, grava `tokens` e `at` e define expiração de 3 s.
- `ModerationHttpClient`: `check(ad)` envia título, descrição, preço e categoria (imagens não são enviadas), valida que a resposta traz `approved` ou `rejected` e devolve `Decision`.
- `ModerationDecisionEntity` e `ModerationDecisionRepository`: tabela `moderation_decisions` com `event_id` como chave primária (idempotência).

---
## 6. Enterprise: aplicação da decisão no `ads-service`

```mermaid
sequenceDiagram
    participant K as Kafka ads.moderation-decided.v1
    participant L as AdModerationListener
    participant R as AdRepository
    participant DB as PostgreSQL
    K->>L: onDecision(payload) (grupo ads-command)
    L->>R: findById(adId)
    alt anúncio não existe
        L-->>K: ignora e confirma
    else existe
        L->>L: approved vira APPROVED, rejected vira REJECTED
        L->>DB: ad.applyModeration(status, motivo) (UPDATE)
    end
```

- `AdModerationListener`:
  - `onDecision(payload)` (`@KafkaListener` grupo `ads-command`, `@RetryableTopic` 4 tentativas, `@Transactional`): aplica o estado FINAL. Receber a mesma decisão duas vezes deixa o mesmo resultado (idempotente). Status desconhecido lança erro e segue para o retry.
  - `onDeadLetter(payload)`: registra que o anúncio pode ficar pendente, com o `eventId`.

---
## 7. Enterprise: projeção no OpenSearch (`ads-query-service`)

```mermaid
sequenceDiagram
    participant K as Kafka ads.moderation-decided.v1
    participant P as AdProjectionConsumer
    participant O as OpenSearchClient
    participant OS as OpenSearch ads-v1
    participant RC as Redis cache
    K->>P: project(payload) (grupo ads-query)
    alt status approved
        P->>O: upsert(SearchDocument)
        O->>OS: PUT /ads-v1/_doc/adId
    else rejected
        P->>O: delete(adId)
        O->>OS: DELETE /ads-v1/_doc/adId (404 é aceito)
    end
    P->>RC: delete(ads:detail:v1:adId)
    Note over P,RC: se o Redis falhar, só registra aviso; o TTL expira a chave
```

- `AdProjectionConsumer`:
  - `project(payload)` (`@KafkaListener` grupo `ads-query`, `@RetryableTopic` 5 tentativas): aprovado vira upsert do documento; rejeitado vira delete; depois invalida a chave do cache do detalhe.
  - `deadLetter(payload)`: registra o `eventId`.
  - `detailKey(id)`: monta a chave `ads:detail:v1:<id>`.
- `OpenSearchClient`:
  - `ensureIndex()`: cria o índice `ads-v1` com tipos explícitos (`adId` keyword, `title` e `description` text, `category` keyword, `price` scaled_float fator 100, `createdAt` date) se ainda não existir. Chamado na subida por `OpenSearchStartup`.
  - `upsert(document)`: `PUT` por `adId`; repetir converge para um único documento.
  - `delete(id)`: remove o documento; ausente já é o estado desejado.
- `OpenSearchStartup`: `ApplicationRunner` que chama `ensureIndex()` ao iniciar.

---
## 8. Enterprise: busca

```mermaid
sequenceDiagram
    participant C as Cliente
    participant G as api-gateway
    participant QC as AdQueryController
    participant RS as AdReadService
    participant O as OpenSearchClient
    participant OS as OpenSearch
    C->>G: GET /api/ads/search?q=...&category=...&cursor=...
    G->>QC: GET /ads/search
    QC->>QC: size entre 1 e 100 (400 se fora)
    QC->>RS: search(q, category, size, cursor)
    RS->>O: search(...)
    O->>OS: bool: multi_match (title^3, description) + filtro term category + search_after
    OS-->>O: hits com valores de ordenação
    O-->>QC: SearchPage(itens, total, relação, próximo cursor)
```

- `AdQueryController`: `search(q, category, size, cursor)` valida o tamanho e delega; `detail(id)` devolve 404 se não achar.
- `OpenSearchClient.search(...)`: monta a consulta (`match_all` sem texto, ou `multi_match` com o título valendo 3 vezes), filtro exato por categoria, ordenação por `createdAt` decrescente e `adId` crescente (desempate), e `search_after` quando há cursor.
- `encodeCursor` e `decodeCursor`: o cursor é os dois valores de ordenação do último item, em JSON e Base64 URL-safe; cursor inválido vira 400.
- `QueryExceptionHandler`: `IllegalArgumentException` vira 400; falha de dependência (`RestClientException` ou `IllegalStateException`) vira 503.

---
## 9. Enterprise: detalhe com cache (`AdReadService.detail`)

```mermaid
flowchart TD
    A[detail adId] --> B{chave ads:detail:v1:adId no Redis?}
    B -- "hit" --> R1[devolve do cache]
    B -- "miss" --> C{SETNX lock da chave, TTL 5 s?}
    C -- "ganhei o lock" --> D[lê o cache de novo]
    D -- "alguém encheu" --> R1
    D -- "vazio" --> E[approvedDetail: OpenSearch find + ads-service GET /ads/id]
    E --> F[grava no Redis com TTL 240 a 360 s e devolve]
    F --> G[libera o lock só se o token for o meu, via Lua]
    C -- "outro ganhou" --> H[espera até 10 x 50 ms lendo o cache]
    H -- "apareceu" --> R1
    H -- "não apareceu" --> I[fallback com bulkhead de 32]
    B -- "Redis fora" --> I
    I -- "vaga" --> E
    I -- "sem vaga" --> X[QueryCapacityExceededException vira 503]
```

- `AdReadService`:
  - `detail(adId)`: cache-aside com trava por chave. Só uma requisição por chave busca nas fontes; as outras esperam e leem o cache (evita estouro de carga). TTL com sorteio de 4 a 6 minutos evita que muitas chaves expirem juntas.
  - `readCache(key)`: lê e desserializa o JSON do Redis.
  - `fallback(adId)`: usado quando o Redis cai ou a espera estoura; protegido por um `Semaphore` de 32 permissões (o bulkhead). Sem permissão, lança `QueryCapacityExceededException` (503).
  - `approvedDetail(adId)`: confirma no OpenSearch que o anúncio está indexado (aprovado) e busca os campos canônicos e as URLs das imagens no `ads-service`.
  - métricas: `ads.cache.hit`, `ads.cache.miss`, `ads.cache.coalesced`, `ads.cache.fallback`, `ads.cache.fallback.rejected`.
- `AdsCommandClient.getDetail(id)`: `GET /ads/{id}` no `ads-service` com timeouts curtos; 404 devolve nulo.
- `OpenSearchClient.find(id)`: lê o documento por id; ausente devolve nulo.

---
## 10. Retry e DLT (os três consumidores)

```mermaid
flowchart LR
    T[tópico principal] --> C{consumidor processa}
    C -- "ok" --> OK[confirma o offset]
    C -- "falha" --> R1[tópico retry 1: espera 1 s]
    R1 --> R2[retry 2: dobra, até 30 s, com sorteio]
    R2 --> R3[retry 3 ...]
    R3 --> D[tópico .dlt]
    D --> H[@DltHandler registra o eventId]
```

- Configuração por consumidor: `moderation-worker` e `ads-command` usam 4 tentativas; a projeção (`ads-query`) usa 5. Espera inicial 1 s, multiplicador 2, máximo 30 s, com sorteio (jitter), sufixo `.dlt`.
- Cada tentativa do `moderation-worker` chama `acquire()` e por isso também gasta cota.
- Reprocessar a DLT é um passo operacional manual.

---
## 11. Mapa de classes por serviço

`ads-service` (`dev.olx.ads`)
- `web`: `AdController`, `CreateAdRequest`, `AdCreatedResponse`, `AdResponse`, `ApiExceptionHandler`.
- `application`: `AdSubmissionService`, `AdQueryService`, `OutboxRelay`, `AdModerationListener`, eventos `AdSubmittedV1` e `AdModerationDecidedV1`, `AdSubmissionResult`, `AdNotFoundException`.
- `domain`: `AdDraft`, `Category`, `AdStatus`.
- `persistence`: `AdEntity`, `AdRepository`, `OutboxEventEntity`, `OutboxEventRepository`.
- `config`: `KafkaTopicConfiguration` (cria os dois tópicos, 3 partições, réplica 1 por padrão).
- `simulation`: `AdTrafficSimulator` (gerador de tráfego de demonstração).

`moderation-worker` (`dev.olx.moderation`)
- `ModerationConsumer`, `GlobalQuotaGate`, `ModerationHttpClient`, `ModerationDecisionEntity`, `ModerationDecisionRepository`, `ClockConfiguration`, eventos `AdSubmittedV1` e `AdModerationDecidedV1`.

`ads-query-service` (`dev.olx.query`)
- `AdQueryController`, `AdReadService`, `AdProjectionConsumer`, `OpenSearchClient`, `OpenSearchStartup`, `AdsCommandClient`, `SearchDocument`, `SearchPage`, `AdDetailResponse`, `QueryExceptionHandler`, `QueryCapacityExceededException`.

`api-gateway` (`dev.olx.gateway`)
- `ApiGatewayApplication` e as rotas declarativas na configuração.

`solutions/simple` (`dev.olx.simple`)
- `web`: `AdController`, `CreateAdRequest`, `AdResponse`, `ApiExceptionHandler`.
- `application`: `AdService`, `AdNotFoundException`.
- `moderation`: `ModerationClient`, `ModerationUnavailableException`.
- `domain`: `Category`, `ModerationStatus`. `persistence`: `AdEntity`, `AdRepository`.
