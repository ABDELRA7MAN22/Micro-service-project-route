# Microshop — five Node.js services, containerised and deployed twice

The application's original README is preserved at `docs/ORIGINAL-README.md`.

A take-home deployment exercise: take an existing five-service shop application, containerise every
service, orchestrate the stack locally with Docker Compose, and deploy the same stack to Kubernetes
through a kustomize overlay for a local kind cluster.

The application code is untouched. Everything here is packaging, runtime configuration and the
deployment path.

## The application

| Component | Port | Responsibility |
|---|---|---|
| gateway | 8080 | Single entry point. Proxies `/api/*` to the services, serves the frontend, rate limits, verifies JWTs |
| user-service | 3001 | Registration, login, user records |
| product-service | 3002 | Product catalogue, seeds the catalogue on first start |
| order-service | 3003 | Orders |
| notification-service | 3004 | Background consumer that turns order events into notifications |
| postgres | 5432 | One instance, four databases: `users_db`, `products_db`, `orders_db`, `notifications_db` |
| redis | 6379 | Rate-limit counters, JWT revocation list, notification queue |

```
                    ┌──────────────┐
   :8080  ─────────▶│   gateway    │
                    └──────┬───────┘
        ┌──────────────┬───┴────────┬──────────────────┐
        ▼              ▼            ▼                  ▼
  user-service   product-service  order-service  notification-service
      :3001           :3002          :3003             :3004
        │              │            │                  │
        └──────────────┴─────┬──────┘                  │
                             ▼                         ▼
                      ┌─────────────┐          ┌─────────────┐
                      │  postgres   │          │    redis    │
                      └─────────────┘          └─────────────┘
```

## Running it with Docker Compose

```bash
cp .env.example .env
./scripts/generate-secrets.sh          # writes the password files into ./secrets
docker compose up -d --build
curl http://localhost:8080/api/health
```

Seven containers: postgres, redis, and the five services. Only the gateway publishes a port.

Run the test suite inside the same network the services use:

```bash
./scripts/test-in-docker.sh
```

21 tests, 21 passing.

## Running it on Kubernetes (kind)

```bash
kind create cluster --name microshop

# the overlay points at locally built images, so they have to be inside the node
kind load docker-image \
  microshop-gateway:latest microshop-user-service:latest microshop-product-service:latest \
  microshop-order-service:latest microshop-notification-service:latest \
  --name microshop

./scripts/k8s-create-secrets.sh        # namespace, secret, and the Postgres init ConfigMap
kubectl apply -k k8s/overlays/local-kind
kubectl -n microshop get pods
```

Reach the application:

```bash
kubectl -n microshop port-forward svc/gateway 8080:8080
curl http://localhost:8080/api/health
```

Expected, and observed:

```json
{"status":"ok","services":{
  "products":{"db":"up","redis":"up","status":"up"},
  "users":{"db":"up","redis":"up","status":"up"},
  "notifications":{"db":"up","redis":"up","consumer":"up","status":"up"},
  "orders":{"db":"up","redis":"up","status":"up"},
  "gateway":{"status":"up","redis":"up"}}}
```

## Layout

```
services/<name>/Dockerfile    one single-stage image per service on node:22-alpine, runs as non-root
docker/entrypoint.sh          shared entrypoint: reads the mounted secrets, builds DATABASE_URL and REDIS_URL, then execs the service
docker-compose.yml            local stack, healthchecks, both networks
scripts/generate-secrets.sh   generates passwords for the compose stack
scripts/test-in-docker.sh     runs the suite against the running stack
scripts/k8s-create-secrets.sh creates the namespace, the Secret and the Postgres init ConfigMap
k8s/base/                     namespace, config, postgres, redis, five services, ingress, network policies
k8s/overlays/local-kind/      rewrites the image names to the locally loaded tags
docs/NOTES.md                 the non-obvious problems and how they were solved
```

## Deployment design

**Images.** Each service has its own single-stage Dockerfile on `node:22-alpine`: it installs
production dependencies with `npm ci --omit=dev`, copies the source, switches to the `node` user and
sets an entrypoint. Every image runs as a non-root user,
and the services run with `readOnlyRootFilesystem: true` and an `emptyDir` mounted at `/tmp` for the
things that need to write. The final image upgrades the base packages and then removes npm and npx,
because they are not needed at runtime and the image should not ship their dependency tree.

**Configuration and secrets.** Non-secret configuration lives in a ConfigMap, and secrets in a
Kubernetes Secret created by `scripts/k8s-create-secrets.sh`. Nothing secret is in git: `.env` and
`./secrets` are ignored, and `.env.example` documents the shape without the values. Postgres and
Redis read their passwords from files, not from environment variables, so a password never shows up
in `docker inspect`, in `kubectl describe`, or in a crash dump.

**Stateful pieces.** Postgres and Redis are StatefulSets with headless Services, one replica each.
Postgres claims a 2Gi volume so its data survives the pod. Redis deliberately uses an `emptyDir`: it
holds rate-limit counters, the JWT revocation list and the notification queue, none of which should
outlive the process. If that ever changes, it is one field.

**Replicas.** The four backend services run two replicas each, so a rolling update never drops
capacity. `product-service` runs one, because it seeds the catalogue when it finds an empty table,
and two replicas would seed twice.

**Probes.** Readiness asks the application's own `/health`. Liveness is a TCP check on the port, not
the health endpoint, so a dependency being down marks a pod not-ready without restarting it in a
loop.

**Network.** Six NetworkPolicies: deny everything by default, then allow DNS, allow ingress to the
gateway, allow the gateway to reach the backends, allow the backends to reach Postgres and Redis,
and allow the backends their egress. Nothing in the namespace can reach the internet, and nothing
outside the namespace can reach anything except the gateway.

**Hardening.** `runAsNonRoot`, `allowPrivilegeEscalation: false`, all capabilities dropped,
`seccompProfile: RuntimeDefault`, resource requests and limits on every container, and
`automountServiceAccountToken: false` on every pod, since none of these workloads talks to the
Kubernetes API.

## Two problems worth naming

Both are in `docs/NOTES.md` with the evidence.

**The service-account token collides with our secret mount.** The secret is mounted at
`/run/secrets`. Kubernetes also projects the service-account token at
`/var/run/secrets/kubernetes.io/serviceaccount`, and in Alpine `/var/run` is a symlink to `/run`, so
the token path lands inside our read-only secret mount. `runc` cannot create the mountpoint and the
container dies with exit code 128 before any of its own code runs. No logs, no application error,
just `CrashLoopBackOff`. The fix is `automountServiceAccountToken: false`.

**kustomize will not read files above its own root.** The Postgres init script lives in
`infra/postgres/init.sql`, outside `k8s/base`, so a `configMapGenerator` pointing at it fails the
build. Rather than copy the SQL into the k8s tree and create a second source of truth, the ConfigMap
is created by `scripts/k8s-create-secrets.sh` with `kubectl create configmap --from-file`.

## Known limitations

- The Ingress needs a controller. `k8s/base/ingress.yaml` is written for one (class `nginx`, host
  `microshop.local`), but a fresh kind cluster has no ingress controller, so it does nothing until
  one is installed. `port-forward` is the path that works out of the box, and it is what the
  commands above use.
- The Secret is created imperatively by a script. In a real cluster it would come from a sealed
  secret, SOPS, or an external secret store.
- Single-node cluster, no autoscaling, no PodDisruptionBudgets, no TLS. None of it is meaningful on
  kind.
- Postgres is a single instance with a single volume. Fine for this exercise, not for production.

## What I would do next

1. Move the Secret to sealed-secrets or External Secrets, so the manifest set is the whole truth.
2. Add a NetworkPolicy test that proves the deny rules actually deny, rather than only that the app
   works.
3. Put the same `/api/health` fan-out behind the readiness probe of the gateway, so it only takes
   traffic when its dependencies are reachable.
4. Add a PodDisruptionBudget on the gateway and the two-replica services.
