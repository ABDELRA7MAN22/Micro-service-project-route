#!/usr/bin/env bash
# Creates the Kubernetes Secret the manifests expect, from the files that
# scripts/generate-secrets.sh wrote. The values never appear in a manifest or
# in git: they go straight from the files into the cluster.
#
# Usage: ./scripts/k8s-create-secrets.sh [namespace]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAMESPACE="${1:-microshop}"

cd "${ROOT_DIR}"

if [ ! -d secrets ]; then
  echo "secrets/ is missing: run ./scripts/generate-secrets.sh first" >&2
  exit 1
fi

kubectl create namespace "${NAMESPACE}" --dry-run=client -o yaml | kubectl apply -f -

kubectl -n "${NAMESPACE}" create secret generic microshop-secrets \
  --from-file=db_password=secrets/db_password \
  --from-file=redis_password=secrets/redis_password \
  --from-file=jwt_secret=secrets/jwt_secret \
  --from-file=internal_token=secrets/internal_token \
  --from-file=admin_password=secrets/admin_password \
  --dry-run=client -o yaml | kubectl apply -f -

# The Postgres init script stays with the application source. It becomes a
# ConfigMap here rather than through kustomize, because kustomize refuses to
# load files from outside its own directory.
kubectl -n "${NAMESPACE}" create configmap postgres-init \
  --from-file=init.sql=infra/postgres/init.sql \
  --dry-run=client -o yaml | kubectl apply -f -

# The images live in a private registry. When a token is supplied, create the
# pull secret the pods use. Without it the script still succeeds, because a
# local kind cluster uses images loaded straight into the node.
if [ -n "${GHCR_TOKEN:-}" ]; then
  kubectl -n "${NAMESPACE}" create secret docker-registry ghcr-credentials \
    --docker-server=ghcr.io \
    --docker-username="${GHCR_USER:-abdelra7man22}" \
    --docker-password="${GHCR_TOKEN}" \
    --dry-run=client -o yaml | kubectl apply -f -
  echo "ghcr-credentials created in namespace ${NAMESPACE}"
else
  echo "GHCR_TOKEN not set: skipping ghcr-credentials, only needed when pulling from ghcr.io"
fi

echo "microshop-secrets created in namespace ${NAMESPACE}"
