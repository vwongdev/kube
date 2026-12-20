#!/bin/bash
# Pushes an image to GitHub Container Registry with gh's token: GH_TOKEN in CI, or a login with write:packages locally
set -euo pipefail

IMAGE_URL=$1

gh auth token | docker login ghcr.io --username "${GITHUB_ACTOR:-$(gh api user --jq .login)}" --password-stdin
docker push "$IMAGE_URL"
