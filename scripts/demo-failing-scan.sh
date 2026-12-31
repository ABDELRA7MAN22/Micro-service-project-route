#!/usr/bin/env bash
# Demonstrates the pipeline's scan gate: the same Trivy settings, pointed at an
# image that is known to carry fixable HIGH/CRITICAL findings. Exits 1 when the
# gate would fail the build. This is a demonstration aid; the pipeline does not
# call it.
set -euo pipefail
IMAGE="${1:-node:14-alpine}"
echo "Scanning ${IMAGE} with the pipeline's settings"
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
  aquasec/trivy:latest image \
  --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 "$IMAGE"
