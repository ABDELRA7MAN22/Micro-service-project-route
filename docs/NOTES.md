# Notes and fixes log

Running log of every problem hit while building this stack, with the cause and the fix. It feeds docs/DOCUMENTATION.md.

## 1. Postgres could not read the database password secret

Symptom: `docker-entrypoint.sh: line 21: /run/secrets/db_password: Permission denied`, then `dependency failed to start: container microshop-postgres-1 is unhealthy`.

Cause: `scripts/generate-secrets.sh` wrote the secret files with mode 0600. Docker Compose bind-mounts file secrets with the host file's permissions, and the container users differ from the host user (postgres and redis run as uid 999, node as uid 1000), so they could not open the file.

Fix: `chmod 0444` on the secret files, applied inside `generate-secrets.sh` so every future run produces the same result. The `secrets/` directory stays 0700, so nothing can list or enter it.

## 2. Postgres entrypoint could not chown its data directory

Symptom: `chmod: /var/lib/postgresql/data: Operation not permitted` and `chown: /run/postgresql: Operation not permitted`.

Cause: `cap_drop: ALL` on the postgres and redis containers. Their official entrypoints chown the data and socket directories before dropping to the service user, which needs specific capabilities.

Fix: keep `cap_drop: ALL` and add back only CHOWN, DAC_OVERRIDE, FOWNER, SETGID and SETUID for those two images. The five application containers keep `cap_drop: ALL` with nothing added.

## 3. kustomize refused to load the Postgres init script

Symptom: `kubectl kustomize k8s/overlays/local-kind` failed with `security; file '/home/abdelrahman/Micro-service-project-route/infra/postgres/init.sql' is not in or below '/home/abdelrahman/Micro-service-project-route/k8s/base'` and produced no manifests.

Cause: `k8s/base/kustomization.yaml` had a `configMapGenerator` pointing at `../../infra/postgres/init.sql`. kustomize only loads files inside its own directory tree, so the base could not build at all.

Fix: the generator is gone. `scripts/k8s-create-secrets.sh` creates the ConfigMap with `kubectl create configmap postgres-init --from-file=init.sql=infra/postgres/init.sql --dry-run=client -o yaml | kubectl apply -f -`, so `init.sql` stays where it is and there is still one copy of it. Note that `kubectl kustomize` printed that error and still exited 0, so an exit-code check alone would have passed a broken build.

## 4. Every service pod sat in ImagePullBackOff

Symptom: `Failed to pull image "microshop-user-service:latest": failed to resolve reference "docker.io/library/microshop-user-service:latest": pull access denied, repository does not exist or may require authorization`.

Cause: the five images existed in the host's Docker, but a kind node has its own containerd store, and nothing had put them there. The overlay rewrites the image names to the plain local tags, so the node tried Docker Hub and was refused.

Fix: `kind load docker-image microshop-gateway:latest microshop-user-service:latest microshop-product-service:latest microshop-order-service:latest microshop-notification-service:latest --name microshop`, then restart the workloads so the new pods resolve locally. The manifests already set `imagePullPolicy: IfNotPresent`, so once the images are in the node nothing is pulled.

## 5. Every pod crashed with exit code 128 and no logs

Symptom: `CrashLoopBackOff`, last state `Terminated`, reason `StartError`, exit code 128, and `kubectl logs` empty both with and without `--previous`. The message was `error mounting ... to rootfs at "/var/run/secrets/kubernetes.io/serviceaccount": create mountpoint ...: mkdirat .../rootfs/run/secrets/kubernetes.io: read-only file system`.

Cause: the secret is mounted at `/run/secrets` read-only, and Kubernetes also projects the service-account token at `/var/run/secrets/kubernetes.io/serviceaccount`. In Alpine `/var/run` is a symlink to `/run`, so the token path falls inside the read-only secret mount and `runc` cannot create the mountpoint. The container dies during setup, before its entrypoint runs, which is why there are no logs. This is not `readOnlyRootFilesystem`: postgres and redis never set it.

Fix: `automountServiceAccountToken: false` on all seven workloads, since none of them calls the Kubernetes API. The alternative, if a token were needed, is to move the secret mount off `/run/secrets`.
