# Microshop — deployment documentation

This document covers everything asked for in the task: the architecture and the decisions behind it,
how to run both the Docker version and the Kubernetes version step by step, how the private
registry, the secrets and the pipeline work, and a comparison of the two runtimes.

The application code is untouched. Everything here is packaging, configuration and delivery.

---

## 1. Architecture

| Component | Port | Responsibility | Database |
|---|---|---|---|
| gateway | 8080 | Single entry point, JWT verification, rate limiting, serves the frontend | none |
| user-service | 3001 | Registration, login, admin seeding | `users_db` |
| product-service | 3002 | Product catalogue, seeds it on first start | `products_db` |
| order-service | 3003 | Orders, calls product-service | `orders_db` |
| notification-service | 3004 | Consumes the Redis stream, writes notifications | `notifications_db` |
| postgres | 5432 | One instance, four databases created by `infra/postgres/init.sql` | — |
| redis | 6379 | Rate-limit counters, JWT revocation list, event stream | — |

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

Only the gateway is reachable from outside, in both runtimes.

---

## 2. Design decisions

**One image per service, single stage.** Each Dockerfile starts from `node:22-alpine`, installs
production dependencies with `npm ci --omit=dev`, copies the source and runs as the `node` user;
there is no builder stage. The gateway image also carries the frontend,
because the gateway is what serves it — that keeps the rule "only the gateway is published" true
without a second web server. The final image upgrades the base packages and then removes npm and npx,
because they are not needed at runtime and the image should not ship their dependency tree.

**Non-root everywhere.** The service images run as uid 1000, Postgres and Redis as uid 999, which is
the uid those images expect. The services additionally run with `readOnlyRootFilesystem: true` and an
`emptyDir` at `/tmp`, because Node and the entrypoint both want somewhere to write.

**Secrets as files, never as environment variables.** `docker/entrypoint.sh` reads each secret from
`/run/secrets/<name>` and exports it for the process. Docker Compose supplies those files through
top-level `secrets:`, Kubernetes through a Secret volume. The reason is that an environment variable
is visible in `docker inspect`, in `kubectl describe pod`, and in any crash dump; a mounted file is
not.

**`automountServiceAccountToken: false`.** The secret volume is mounted at `/run/secrets`, and
Kubernetes projects the service-account token at `/var/run/secrets/kubernetes.io/serviceaccount`. In
Alpine `/var/run` is a symlink to `/run`, so the token path lands inside the read-only secret mount,
`runc` cannot create the mountpoint, and every pod dies with exit code 128 before running any of its
own code. No workload here talks to the Kubernetes API, so the token is switched off.

**`product-service` runs a single replica.** It seeds the catalogue when it finds an empty table. Two
replicas would seed twice. Every other stateless service runs two.

**Postgres is a StatefulSet with a volume; Redis is a StatefulSet with an `emptyDir`.** Postgres data
must survive the pod. Redis holds rate-limit counters, the revocation list and the queue, all of which
should not outlive the process. If that changes it is one field.

**The Postgres init script becomes a ConfigMap from a script, not from kustomize.** `kustomize`
refuses to load files above its own root, and the script lives in `infra/postgres/init.sql`. Copying
it into the k8s tree would create a second source of truth, so `scripts/k8s-create-secrets.sh`
creates the ConfigMap with `kubectl create configmap --from-file`.

**Two overlays.** `k8s/overlays/local-kind` rewrites the image names to images loaded into the node,
which is how a kind cluster works without a registry. `k8s/overlays/ghcr` keeps the registry image
names and adds the `imagePullSecrets` the pods need. The base is shared.

**Images are tagged with the commit SHA, and `latest`.** The SHA tag is what a deployment should
reference, because it is immutable. `latest` exists only for convenience.

---

## 3. Running the Docker version

Prerequisites: Docker Engine with the Compose plugin.

```bash
git clone https://github.com/ABDELRA7MAN22/Micro-service-project-route.git
cd Micro-service-project-route

cp .env.example .env
./scripts/generate-secrets.sh      # writes strong random values into ./secrets
docker compose up -d --build
```

Check it:

```bash
docker compose ps                                   # seven containers, five healthy services
curl http://localhost:8080/api/health               # every service reports up
open http://localhost:8080                          # the store frontend
```

Run the tests against the running stack:

```bash
./scripts/test-in-docker.sh
```

Admin login uses the email in `ADMIN_EMAIL` (default `admin@shop.local`) and the password generated
into `secrets/admin_password`:

```bash
curl -s -X POST http://localhost:8080/api/users/login \
  -H 'content-type: application/json' \
  -d "{\"email\":\"admin@shop.local\",\"password\":\"$(cat secrets/admin_password)\"}"
```

Tear down:

```bash
docker compose --profile test down -v
```

Only `8080` is published. Postgres, Redis and the four backend services are on the internal network
and have no host port, which is why the test suite runs as a container on that network rather than
from the host.

---

## 4. Running the Kubernetes version

Prerequisites: Docker, `kubectl`, `kind`.

```bash
kind create cluster --name microshop

# the local overlay references images by their local names, so they must be inside the node
docker compose build
kind load docker-image \
  microshop-gateway:latest microshop-user-service:latest microshop-product-service:latest \
  microshop-order-service:latest microshop-notification-service:latest \
  --name microshop

./scripts/k8s-create-secrets.sh      # namespace, Secret, Postgres init ConfigMap
kubectl apply -k k8s/overlays/local-kind
kubectl -n microshop get pods
```

Reach it:

```bash
kubectl -n microshop port-forward svc/gateway 8080:8080
curl http://localhost:8080/api/health
```

`k8s/base/ingress.yaml` declares the route for a cluster that has an ingress controller (class
`nginx`, host `microshop.local`). A fresh kind cluster does not have one, which is why the commands
above use `port-forward`. To use the Ingress instead, install a controller first:

```bash
kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/main/deploy/static/provider/kind/deploy.yaml
```

To run the same manifests against the private registry instead of locally loaded images, use the
other overlay and give the script a token:

```bash
GHCR_TOKEN="$(gh auth token)" ./scripts/k8s-create-secrets.sh
kubectl apply -k k8s/overlays/ghcr
```

---

## 5. The private registry

Images live in GitHub Container Registry under `ghcr.io/abdelra7man22/microshop-<service>`, pushed by
the pipeline, never by hand.

- The pipeline authenticates with the workflow's own `GITHUB_TOKEN` and the `packages: write`
  permission granted to that job only.
- Every push produces two tags: the full commit SHA and `latest`.
- Packages are set to private visibility, so a pull needs credentials. The cluster gets them through
  an `imagePullSecret` named `ghcr-credentials`, which `scripts/k8s-create-secrets.sh` creates when
  `GHCR_TOKEN` is exported, and which `k8s/overlays/ghcr` attaches to every pod.
- Locally, `docker login ghcr.io` is all that is needed to pull.

Pulling from the registry by hand:

```bash
echo "$(gh auth token)" | docker login ghcr.io -u abdelra7man22 --password-stdin
docker pull ghcr.io/abdelra7man22/microshop-gateway:<sha>
```

---

## 6. Secrets management

Five secrets exist: `db_password`, `redis_password`, `jwt_secret`, `internal_token`, `admin_password`.

| Where | How |
|---|---|
| Generation | `scripts/generate-secrets.sh` writes random hex values into `./secrets/`: 24 bytes for `db_password` and `redis_password`, 32 for `jwt_secret` and `internal_token`, 12 for `admin_password` |
| Docker | top-level `secrets:` in `docker-compose.yml`, mounted at `/run/secrets` |
| Kubernetes | one Secret, `microshop-secrets`, created by `scripts/k8s-create-secrets.sh` |
| Consumption | `docker/entrypoint.sh` reads the file and exports the variable for the process only |
| Git | `.gitignore` excludes `secrets/` and `.env`; only `.env.example` is committed |

Nothing secret is in the repository, in an image layer, or in a plain environment variable in a
manifest. `gitleaks` runs on every push and every pull request over the full history to keep it that
way.

**In production** the imperative script would be replaced by one of:

- **Sealed Secrets** — the encrypted `SealedSecret` is committed, so the manifest set stays the whole
  truth, and only the cluster can decrypt it.
- **External Secrets Operator** — the Secret is synced from AWS Secrets Manager, Vault or GCP Secret
  Manager, with rotation handled outside the repo.
- **Vault with the Agent Injector** — secrets are injected into the pod at admission time and never
  stored in etcd at all.

The `imagePullSecret` would follow the same route, or the cluster would use a node-level credential
provider instead of a static docker config.

---

## 7. The pipeline

`.github/workflows/ci.yml` runs on every push to `main`, every pull request, and on demand.

| Job | What it does | Fails the run when |
|---|---|---|
| `secret-scan` | gitleaks over the full history | any secret-shaped string is found |
| `lint` | hadolint on all five Dockerfiles, kubeconform on the rendered manifests | a Dockerfile error, or an invalid manifest |
| `test` | generates secrets, brings the whole stack up with Compose, waits for `/api/health` to report ok, runs the integration suite | the stack never becomes healthy, or any test fails |
| `build-scan-push` | builds each image, scans it with Trivy, generates a CycloneDX SBOM and uploads it with the scan report, then pushes the image to GHCR | a fixable HIGH or CRITICAL vulnerability is found; the push never happens |
| `summary` | prints the result of the three gates | never |

`.github/workflows/codeql.yml` runs CodeQL over the JavaScript on every push, every pull request, and
weekly.

`.github/workflows/deploy.yml` is manual (`workflow_dispatch`). It takes a commit SHA, writes the
kubeconfig from the `KUBECONFIG_B64` secret, applies `k8s/overlays/ghcr`, points every deployment at
that SHA, and waits for the rollout.

Credentials: `GITHUB_TOKEN` for the registry, `KUBECONFIG_B64` for the cluster. Nothing is hardcoded,
and the workflow-level permissions grant only `contents: read`; each job widens them for itself.

`.github/dependabot.yml` opens weekly pull requests for npm dependencies in the five services and the
test suite, for the five Dockerfiles, and for the actions used by the workflows.

### Security tooling

| Tool | Covers | Where it runs |
|---|---|---|
| gitleaks | secrets in the code and the history | `ci.yml`, every push and PR |
| Trivy | OS and library vulnerabilities in the built images | `ci.yml`, every build |
| SBOM (CycloneDX) | a machine-readable inventory of everything inside each image | `ci.yml`, every build |
| hadolint | Dockerfile correctness and hygiene | `ci.yml`, every push and PR |
| CodeQL | static analysis of the JavaScript | `codeql.yml`, every push, PR and weekly |
| kubeconform | Kubernetes manifest validation against the API schema | `ci.yml`, every push and PR |
| Dependabot | dependency updates | weekly, opens PRs |

---

## 8. Docker versus Kubernetes

| | Docker Compose | Kubernetes |
|---|---|---|
| Unit of deployment | one container per service | a Deployment or StatefulSet per service |
| Scaling | manual, `--scale` | declarative replicas, or an HPA |
| Restart on failure | `restart:` policy, per container | controller reconciles the desired state |
| Health | `healthcheck:` runs a command inside the container | readiness and liveness probes, and a failing readiness probe removes the pod from the Service |
| Configuration | `.env` and Compose variables | ConfigMap |
| Secrets | Compose `secrets:`, mounted at `/run/secrets` | Secret volume, same path |
| Networking | a bridge network, service names resolve | Services and DNS; nothing is published unless asked |
| Isolation | network membership only | namespaces plus NetworkPolicies that deny by default |
| Storage | named volumes | PersistentVolumeClaims, and `emptyDir` where nothing must persist |
| Entry point | the published port on the host | Ingress, or `port-forward` on a local cluster |
| Rolling updates | `docker compose up` recreates containers | rolling update with readiness gating |
| Operational cost | one file, one host, minutes to run | a cluster to run and maintain |
| Best for | development, a single host, small deployments | multi-node, scaling, isolation, self-healing |

Both runtimes use the same images and the same `/run/secrets` contract, so the application does not
know which one it is running under.

---

## 9. Acceptance criteria

| Criterion | Where to see it |
|---|---|
| `docker compose up` brings the system up, app works at `:8080` | section 3 |
| `kubectl apply` brings the same system up | section 4 |
| Admin login works with the generated password | section 3, the curl example |
| `scripts/test.sh` passes against a running stack | `./scripts/test-in-docker.sh`, and `bash scripts/test.sh` against a stack with the data ports reachable |
| `git log -p` and the images contain no secrets | gitleaks job, and `.gitignore` |
| Only the gateway is reachable from outside | one `ports:` entry in Compose; one Ingress in Kubernetes |
| A HIGH/CRITICAL image fails the pipeline | the Trivy step, `exit-code: 1`; `scripts/demo-failing-scan.sh` reproduces the same gate on demand against a deliberately old image, so the refusal can be shown without touching the real images |

---

## 10. Evidence

These screenshots were captured on the machine that ran the work. The cluster screenshots come from the
private-registry deployment, where the pods run the images published to `ghcr.io/abdelra7man22/microshop-*`.
The GitHub-side shots, the green pipeline run and the private packages list, are part of this set too.

### The Docker stack

| Image | What it proves |
|---|---|
| ![Store login page on the Docker stack](screenshots/04-app-login.jpg) | The store login page at `localhost:8080`, with all five services green in the header |
| ![Product grid](screenshots/05-app-shop.jpg) | Signed in as a customer, the product grid served by the running stack |
| ![Cart with three items](screenshots/06-app-cart.jpg) | Three items in the cart, total $507.00 |
| ![Order confirmed](screenshots/07-app-orders.jpg) | Order #8 confirmed at $507.00 |
| ![Health endpoint in the browser](screenshots/08-health-http.jpg) | The same health JSON in the browser at `localhost:8080/api/health` |

### The Kubernetes stack

| Image | What it proves |
|---|---|
| ![Cluster workloads](screenshots/01-cluster-pods.jpg) | `kubectl get nodes`, `get pods` and `get deployments` on the kind cluster, every pod Running |
| ![Health from inside the pod](screenshots/02-cluster-health.jpg) | The `/api/health` JSON fetched from inside the gateway pod |
| ![Store through the port-forward](screenshots/12-app-kubernetes-login.jpg) | The store through the Kubernetes port-forward at `localhost:8090`, login page |
| ![Signed in through the port-forward](screenshots/13-app-kubernetes-shop.jpg) | The same at `localhost:8090`, signed in, a cart with two items, products served from Postgres |

### The registry

| Image | What it proves |
|---|---|
| ![Pods running registry images](screenshots/03-registry-images.jpg) | Pods whose IMAGE column shows `ghcr.io/abdelra7man22/microshop-*:43ce2b1...` |
| ![Private packages](screenshots/10-registry-private.jpg) | The packages page: five packages, every one Private, each linked to `ABDELRA7MAN22/Micro-service-project-route` |

### The pipeline

| Image | What it proves |
|---|---|
| ![Green pipeline run](screenshots/09-pipeline-green.jpg) | Actions run #4, Success in 1m 51s, every job green and "No leaks detected" |
| ![Scan artifacts](screenshots/11-scan-artifacts.jpg) | The run's artifacts: the gitleaks SARIF plus five Trivy reports |

---

## 11. Known limitations and next steps

- The Ingress needs a controller that a fresh kind cluster does not have; `port-forward` is the path
  that works out of the box.
- The Secret is created imperatively. Sealed Secrets or External Secrets would make the manifests
  self-sufficient.
- The deploy workflow needs a kubeconfig secret and a cluster reachable from GitHub; on a laptop that
  means a tunnel, so it is manual by design.
- Single-node cluster, no HPA, no PodDisruptionBudgets, no TLS.
- Postgres is one instance on one volume. Fine for this exercise, not for production.
- The scan gate is demonstrated on demand by `scripts/demo-failing-scan.sh`, which points the pipeline's Trivy settings at a deliberately old image and exits non-zero when findings exist.
- Not done from the optional list: cosign signing, a Helm chart, TLS, and Prometheus/Grafana.
